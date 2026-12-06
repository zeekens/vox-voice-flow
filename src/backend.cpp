#include "backend.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QLocalSocket>
#include <QLockFile>
#include <QSet>
#include <QUuid>
#include <QVariantMap>

#include <memory>

namespace {

ToolPaths resolveBackendTools(const Store &store, ToolPaths tools) {
    if (tools.workerSocketPath.isEmpty() && tools.agy == QLatin1String("agy"))
        tools.workerSocketPath = store.workerSocketPath();
    return tools;
}

} // namespace

Backend::Backend(const Store &store, const ToolPaths &tools, QObject *parent)
    : QObject(parent),
      m_store(store),
      m_pipeline(resolveBackendTools(m_store, tools), this) {
    m_config = m_store.loadConfig();
    QFile cfgFile(m_store.configPath());
    if (cfgFile.open(QIODevice::ReadOnly))
        m_lastConfigBytes = cfgFile.readAll();
    m_history = m_store.loadHistory();
    m_usage = m_store.loadUsage();
    m_selectedHistoryIndex = m_history.isEmpty() ? -1 : 0;

    m_elapsedTimer.setInterval(1000);
    connect(&m_elapsedTimer, &QTimer::timeout, this, [this]() {
        ++m_elapsedSeconds;
        emit elapsedSecondsChanged();
    });

    m_silenceWatchTimer.setInterval(150);
    connect(&m_silenceWatchTimer, &QTimer::timeout, this, [this]() {
        if (!m_recording || !m_waitingForSilence) {
            m_silenceWatchTimer.stop();
            m_waitingForSilence = false;
            return;
        }
        const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - m_recordingStartedMs;
        if (Pipeline::wavTailRms(m_activeWavPath, 300) < 90.0)
            m_silentStreakMs += 150;
        else
            m_silentStreakMs = 0;

        if (m_silentStreakMs >= 1200 || elapsed >= 120000) {
            m_silenceWatchTimer.stop();
            m_waitingForSilence = false;
            toggleRecording();
        }
    });

    m_watchDebounce.setSingleShot(true);
    m_watchDebounce.setInterval(100);
    connect(&m_watchDebounce, &QTimer::timeout, this, &Backend::reloadFromDisk);

    connect(&m_watcher, &QFileSystemWatcher::fileChanged, this, [this]() {
        if (QDateTime::currentMSecsSinceEpoch() - m_lastOwnWriteMs < 250) {
            armWatchers();
            return;
        }
        m_watchDebounce.start();
    });
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this]() {
        if (QDateTime::currentMSecsSinceEpoch() - m_lastOwnWriteMs < 250) {
            armWatchers();
            return;
        }
        m_watchDebounce.start();
    });

    connect(&m_pipeline, &Pipeline::recordingStarted, this, [this]() {
        m_elapsedSeconds = 0;
        m_recordingStartedMs = QDateTime::currentMSecsSinceEpoch();
        m_waitingForSilence = false;
        m_silentStreakMs = 0;
        m_silenceWatchTimer.stop();
        emit elapsedSecondsChanged();
        m_elapsedTimer.start();
        setStatus(true, false, QStringLiteral("recording"), activeModeName());
        if (QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox"))
            Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                   QStringLiteral("listening"), activeModeName());
        if (m_config.notifyOnEvents && !m_config.borderGlow)
            m_pipeline.sendNotification(QStringLiteral("Vox"),
                                        QStringLiteral("Listening (%1)...").arg(activeModeName()), 0);
    });

    connect(&m_pipeline, &Pipeline::recordingFailed, this, [this](const QString &error) {
        m_elapsedTimer.stop();
        m_silenceWatchTimer.stop();
        m_waitingForSilence = false;
        if (!m_activeWavPath.isEmpty())
            QFile::remove(m_activeWavPath);
        m_activeWavPath.clear();
        if (QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox")) {
            if (m_config.borderGlow) {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("error"), activeModeName(), error, 4500);
            } else {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("hide"));
            }
        }
        setStatus(false, false, QStringLiteral("error"), {}, error);
        if (m_config.notifyOnEvents && !m_config.borderGlow)
            m_pipeline.sendNotification(QStringLiteral("Vox"), error, 6000);
    });

    connect(&m_pipeline, &Pipeline::recordingStopped, this, [this](const QString &wavPath, int durationMs) {
        m_elapsedTimer.stop();
        m_silenceWatchTimer.stop();
        m_waitingForSilence = false;
        setStatus(false, true, QStringLiteral("transcribing"), m_config.transcriptionBackend);
        if (QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox"))
            Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                   QStringLiteral("transcribing"), activeModeName());
        if (m_config.notifyOnEvents && !m_config.borderGlow)
            m_pipeline.sendNotification(QStringLiteral("Vox"), QStringLiteral("Transcribing..."), 0);
        m_lastRunWasPaste = m_config.autoPaste;
        m_pipeline.runAudioPipeline(wavPath, m_config, {}, {}, m_config.autoPaste, durationMs);
    });

    connect(&m_pipeline, &Pipeline::stageChanged, this, [this](const QString &stage) {
        const QString detail = stage == QLatin1String("processing") ? m_config.postProcessBackend
                                                                    : m_config.transcriptionBackend;
        setStatus(false, true, stage, detail);
    });

    connect(&m_pipeline, &Pipeline::finished, this, &Backend::handlePipelineFinished);

    armWatchers();
}

Backend::~Backend() {
    if (m_ipcServer.isListening()) {
        m_ipcServer.close();
        QFile::remove(m_store.socketPath());
    }
}

bool Backend::startIpcServer() {
    const QString sockPath = m_store.socketPath();
    QDir().mkpath(QFileInfo(sockPath).absolutePath());

    QLockFile lock(sockPath + QStringLiteral(".lock"));
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(500))
        return false;

    QLocalSocket probe;
    probe.connectToServer(sockPath);
    if (probe.waitForConnected(150)) {
        probe.disconnectFromServer();
        return false;
    }
    QLocalServer::removeServer(sockPath);

    m_ipcServer.setSocketOptions(QLocalServer::UserAccessOption);
    if (!m_ipcServer.listen(sockPath))
        return false;

    struct IpcClientState {
        QByteArray buf;
        bool handled = false;
    };
    connect(&m_ipcServer, &QLocalServer::newConnection, this, [this]() {
        while (QLocalSocket *client = m_ipcServer.nextPendingConnection()) {
            auto state = std::make_shared<IpcClientState>();
            connect(client, &QLocalSocket::readyRead, client, [this, client, state]() {
                if (state->handled)
                    return;
                state->buf.append(client->readAll());
                const qsizetype nl = state->buf.indexOf('\n');
                if (nl < 0)
                    return;
                state->handled = true;
                const QString cmd = QString::fromUtf8(state->buf.left(nl)).trimmed();
                handleIpcCommand(cmd);
                client->write("ok\n");
                client->flush();
                client->disconnectFromServer();
            });
            connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
        }
    });
    return true;
}

QString Backend::activeModeName() const {
    return Store::findMode(m_config, m_config.activeModeId).name;
}

bool Backend::openaiKeyFromEnv() const {
    return !qEnvironmentVariable("OPENAI_API_KEY").trimmed().isEmpty();
}

QVariantList Backend::modes() const {
    QVariantList list;
    for (const Mode &mode : m_config.modes) {
        QVariantMap map;
        map.insert(QStringLiteral("id"), mode.id);
        map.insert(QStringLiteral("name"), mode.name);
        map.insert(QStringLiteral("prompt"), mode.prompt);
        map.insert(QStringLiteral("builtin"), mode.builtin);
        map.insert(QStringLiteral("active"), mode.id == m_config.activeModeId);
        list.append(map);
    }
    return list;
}

QVariantList Backend::history() const {
    QVariantList list;
    for (const HistoryEntry &entry : m_history) {
        QVariantMap map;
        map.insert(QStringLiteral("id"), entry.id);
        map.insert(QStringLiteral("timestamp"), entry.timestamp);
        map.insert(QStringLiteral("durationMs"), entry.durationMs);
        map.insert(QStringLiteral("modeId"), entry.modeId);
        map.insert(QStringLiteral("modeName"), entry.modeName);
        map.insert(QStringLiteral("language"), entry.language);
        map.insert(QStringLiteral("transcriptionBackend"), entry.transcriptionBackend);
        map.insert(QStringLiteral("postProcessBackend"), entry.postProcessBackend);
        map.insert(QStringLiteral("rawText"), entry.rawText);
        map.insert(QStringLiteral("finalText"), entry.finalText);
        map.insert(QStringLiteral("error"), entry.error);
        qint64 totalTok = 0;
        qint64 inTok = 0;
        qint64 outTok = 0;
        qint64 audioInTok = 0;
        qint64 textInTok = 0;
        QVariantList usageList;
        for (const TokenUsage &u : entry.usages) {
            const qint64 uTot = u.totalTokens > 0 ? u.totalTokens : (u.inputTokens + u.outputTokens);
            totalTok += uTot;
            inTok += u.inputTokens;
            outTok += u.outputTokens;
            audioInTok += u.audioInputTokens;
            textInTok += u.textInputTokens;
            QVariantMap uMap;
            uMap.insert(QStringLiteral("backend"), u.backend);
            uMap.insert(QStringLiteral("model"), u.model);
            uMap.insert(QStringLiteral("inputTokens"), u.inputTokens);
            uMap.insert(QStringLiteral("audioInputTokens"), u.audioInputTokens);
            uMap.insert(QStringLiteral("textInputTokens"), u.textInputTokens);
            uMap.insert(QStringLiteral("outputTokens"), u.outputTokens);
            uMap.insert(QStringLiteral("totalTokens"), uTot);
            uMap.insert(QStringLiteral("audioSeconds"), u.audioSeconds);
            usageList.append(uMap);
        }
        map.insert(QStringLiteral("totalTokens"), totalTok);
        map.insert(QStringLiteral("inputTokens"), inTok);
        map.insert(QStringLiteral("outputTokens"), outTok);
        map.insert(QStringLiteral("audioInputTokens"), audioInTok);
        map.insert(QStringLiteral("textInputTokens"), textInTok);
        map.insert(QStringLiteral("usages"), usageList);
        list.append(map);
    }
    return list;
}

QVariantList Backend::modelUsage() const {
    QVariantList list;
    for (const ModelUsageStats &s : m_usage) {
        QVariantMap map;
        map.insert(QStringLiteral("backend"), s.backend);
        map.insert(QStringLiteral("model"), s.model);
        map.insert(QStringLiteral("requests"), s.requests);
        map.insert(QStringLiteral("inputTokens"), s.inputTokens);
        map.insert(QStringLiteral("audioInputTokens"), s.audioInputTokens);
        map.insert(QStringLiteral("textInputTokens"), s.textInputTokens);
        map.insert(QStringLiteral("outputTokens"), s.outputTokens);
        map.insert(QStringLiteral("totalTokens"), s.totalTokens);
        map.insert(QStringLiteral("audioSeconds"), s.audioSeconds);
        map.insert(QStringLiteral("lastUsed"), s.lastUsed);
        list.append(map);
    }
    return list;
}

qint64 Backend::totalTokensUsed() const {
    qint64 total = 0;
    for (const ModelUsageStats &s : m_usage)
        total += s.totalTokens;
    return total;
}

qint64 Backend::totalInputTokens() const {
    qint64 total = 0;
    for (const ModelUsageStats &s : m_usage)
        total += s.inputTokens;
    return total;
}

qint64 Backend::totalOutputTokens() const {
    qint64 total = 0;
    for (const ModelUsageStats &s : m_usage)
        total += s.outputTokens;
    return total;
}

qint64 Backend::totalRequests() const {
    qint64 total = 0;
    for (const ModelUsageStats &s : m_usage)
        total += s.requests;
    return total;
}

QVariantList Backend::replacements() const {
    QVariantList list;
    for (const ReplacementRule &rule : m_config.replacements) {
        QVariantMap map;
        map.insert(QStringLiteral("from"), rule.from);
        map.insert(QStringLiteral("to"), rule.to);
        map.insert(QStringLiteral("caseSensitive"), rule.caseSensitive);
        list.append(map);
    }
    return list;
}

void Backend::toggleRecording() {
    if (m_recording) {
        setStatus(false, true, QStringLiteral("transcribing"), m_config.transcriptionBackend);
        m_pipeline.stopRecording();
        return;
    }
    if (m_busy || m_pipeline.isRecording())
        return;

    m_activeWavPath = m_store.runtimeDir() + QStringLiteral("/vox-gui-")
                      + QUuid::createUuid().toString(QUuid::Id128).left(8) + QStringLiteral(".wav");
    m_pipeline.startRecording(m_activeWavPath);
    if (m_pipeline.tools().agy == QLatin1String("agy") && !m_pipeline.tools().workerSocketPath.isEmpty())
        Pipeline::ensureWarmWorker(m_store, m_config, QCoreApplication::applicationFilePath());
}

void Backend::cancelOperation() {
    m_elapsedTimer.stop();
    m_silenceWatchTimer.stop();
    m_waitingForSilence = false;
    m_pipeline.cancel();
    if (!m_activeWavPath.isEmpty()) {
        QFile::remove(m_activeWavPath);
        m_activeWavPath.clear();
    }
    if (QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox"))
        Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                               QStringLiteral("hide"));
    setStatus(false, false, QStringLiteral("idle"));
}

void Backend::clearError() {
    if (m_errorMessage.isEmpty() && m_statusPhase != QLatin1String("error"))
        return;
    setStatus(m_recording, m_busy, m_recording ? QStringLiteral("recording") : QStringLiteral("idle"));
}

void Backend::selectMode(const QString &id) {
    for (const Mode &mode : m_config.modes) {
        if (mode.id == id) {
            if (m_config.activeModeId != id) {
                m_config.activeModeId = id;
                persistConfig();
                emit configChanged();
            }
            return;
        }
    }
}

QString Backend::saveMode(const QString &id, const QString &name, const QString &prompt) {
    const QString cleanName = name.trimmed();
    if (cleanName.isEmpty())
        return {};

    QString targetId = id.trimmed();
    if (!targetId.isEmpty()) {
        for (Mode &mode : m_config.modes) {
            if (mode.id == targetId) {
                mode.name = cleanName;
                mode.prompt = prompt.trimmed();
                persistConfig();
                emit configChanged();
                return targetId;
            }
        }
    }

    targetId = Store::slugifyModeId(cleanName);
    QSet<QString> existing;
    for (const Mode &mode : m_config.modes)
        existing.insert(mode.id);
    if (existing.contains(targetId)) {
        int suffix = 2;
        while (existing.contains(QStringLiteral("%1-%2").arg(targetId).arg(suffix)))
            ++suffix;
        targetId = QStringLiteral("%1-%2").arg(targetId).arg(suffix);
    }

    m_config.modes.append({targetId, cleanName, prompt.trimmed(), false});
    m_config.activeModeId = targetId;
    persistConfig();
    emit configChanged();
    return targetId;
}

void Backend::deleteMode(const QString &id) {
    if (m_config.modes.size() <= 1)
        return;
    for (int i = 0; i < m_config.modes.size(); ++i) {
        if (m_config.modes[i].id == id && !m_config.modes[i].builtin) {
            m_config.modes.removeAt(i);
            if (m_config.activeModeId == id)
                m_config.activeModeId = m_config.modes.first().id;
            persistConfig();
            emit configChanged();
            return;
        }
    }
}

void Backend::resetDefaultModes() {
    QList<Mode> merged = Store::defaultModes();
    QSet<QString> builtinIds;
    for (const Mode &m : merged)
        builtinIds.insert(m.id);
    for (const Mode &existing : m_config.modes) {
        if (!builtinIds.contains(existing.id) && !existing.builtin)
            merged.append(existing);
    }
    m_config.modes = merged;
    m_config.activeModeId = Store::findMode(m_config, m_config.activeModeId).id;
    persistConfig();
    emit configChanged();
}

void Backend::setLanguage(const QString &language) {
    if (language != QLatin1String("auto") && language != QLatin1String("en") && language != QLatin1String("sv"))
        return;
    if (m_config.language == language)
        return;
    m_config.language = language;
    persistConfig();
    emit configChanged();
}

void Backend::setTranscriptionBackend(const QString &backend) {
    if (backend != QLatin1String("openai") && backend != QLatin1String("agy")
        && backend != QLatin1String("superwhisper") && backend != QLatin1String("custom"))
        return;
    if (m_config.transcriptionBackend == backend)
        return;
    m_config.transcriptionBackend = backend;
    persistConfig();
    emit configChanged();
}

void Backend::setPostProcessBackend(const QString &backend) {
    if (backend != QLatin1String("none") && backend != QLatin1String("agy") && backend != QLatin1String("codex"))
        return;
    if (m_config.postProcessBackend == backend)
        return;
    m_config.postProcessBackend = backend;
    persistConfig();
    emit configChanged();
}

void Backend::setAgyModel(const QString &model) {
    const QString cleaned = model.trimmed();
    if (m_config.agyModel == cleaned)
        return;
    m_config.agyModel = cleaned;
    persistConfig();
    emit configChanged();
}

void Backend::setCodexModel(const QString &model) {
    const QString cleaned = model.trimmed();
    if (m_config.codexModel == cleaned)
        return;
    m_config.codexModel = cleaned;
    persistConfig();
    emit configChanged();
}

void Backend::setOpenaiApiKey(const QString &key) {
    const QString cleaned = key.trimmed();
    if (m_config.openaiApiKey == cleaned)
        return;
    m_config.openaiApiKey = cleaned;
    persistConfig();
    emit configChanged();
}

void Backend::setOpenaiModel(const QString &model) {
    const QString cleaned = model.trimmed();
    if (m_config.openaiModel == cleaned)
        return;
    m_config.openaiModel = cleaned;
    persistConfig();
    emit configChanged();
}

void Backend::setOpenaiBaseUrl(const QString &url) {
    const QString cleaned = url.trimmed();
    if (m_config.openaiBaseUrl == cleaned)
        return;
    m_config.openaiBaseUrl = cleaned;
    persistConfig();
    emit configChanged();
}

void Backend::setCustomSttCommand(const QString &command) {
    if (m_config.customSttCommand == command)
        return;
    m_config.customSttCommand = command;
    persistConfig();
    emit configChanged();
}

void Backend::setAutoPaste(bool enabled) {
    if (m_config.autoPaste == enabled)
        return;
    m_config.autoPaste = enabled;
    persistConfig();
    emit configChanged();
}

void Backend::setNotifyOnEvents(bool enabled) {
    if (m_config.notifyOnEvents == enabled)
        return;
    m_config.notifyOnEvents = enabled;
    persistConfig();
    emit configChanged();
}

void Backend::setBorderGlow(bool enabled) {
    if (m_config.borderGlow == enabled)
        return;
    m_config.borderGlow = enabled;
    persistConfig();
    if (!enabled && QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox")) {
        Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                               QStringLiteral("hide"));
    }
    emit configChanged();
}

void Backend::setGlowIntensity(double intensity) {
    const double clamped = qBound(0.10, intensity, 1.00);
    if (qFuzzyCompare(1.0 + m_config.glowIntensity, 1.0 + clamped))
        return;
    m_config.glowIntensity = clamped;
    persistConfig();
    emit configChanged();
}

void Backend::addVocabularyTerm(const QString &term) {
    const QString cleaned = term.trimmed();
    if (cleaned.isEmpty() || m_config.vocabularyTerms.contains(cleaned))
        return;
    m_config.vocabularyTerms.append(cleaned);
    persistConfig();
    emit configChanged();
}

void Backend::removeVocabularyTerm(const QString &term) {
    if (m_config.vocabularyTerms.removeAll(term) > 0) {
        persistConfig();
        emit configChanged();
    }
}

void Backend::addReplacement(const QString &from, const QString &to, bool caseSensitive) {
    const QString cleanFrom = from.trimmed();
    const QString cleanTo = to.trimmed();
    if (cleanFrom.isEmpty() || cleanTo.isEmpty())
        return;
    m_config.replacements.append({cleanFrom, cleanTo, caseSensitive});
    persistConfig();
    emit configChanged();
}

void Backend::removeReplacement(int index) {
    if (index < 0 || index >= m_config.replacements.size())
        return;
    m_config.replacements.removeAt(index);
    persistConfig();
    emit configChanged();
}

void Backend::setSelectedHistoryIndex(int index) {
    const int clamped = m_history.isEmpty() ? -1 : qBound(0, index, static_cast<int>(m_history.size()) - 1);
    if (m_selectedHistoryIndex == clamped)
        return;
    m_selectedHistoryIndex = clamped;
    emit selectedHistoryIndexChanged();
}

void Backend::copyHistoryText(int index, bool useRaw) {
    if (index < 0 || index >= m_history.size())
        return;
    const HistoryEntry &entry = m_history[index];
    const QString text = useRaw && !entry.rawText.isEmpty() ? entry.rawText : entry.finalText;
    if (text.isEmpty())
        return;
    if (auto *clipboard = QGuiApplication::clipboard())
        clipboard->setText(text);
    m_pipeline.deliverText(text, false);
}

void Backend::rerunHistory(int index, const QString &modeId, const QString &backendOverride) {
    if (m_busy || m_recording || index < 0 || index >= m_history.size())
        return;
    const HistoryEntry &entry = m_history[index];
    const QString source = !entry.rawText.isEmpty() ? entry.rawText : entry.finalText;
    if (source.isEmpty())
        return;

    const QString targetBackend = backendOverride.isEmpty()
                                      ? (m_config.postProcessBackend == QLatin1String("none")
                                             ? QStringLiteral("agy")
                                             : m_config.postProcessBackend)
                                      : backendOverride;
    setStatus(false, true, QStringLiteral("processing"), targetBackend);
    m_lastRunWasPaste = false;
    m_pipeline.runTextPipeline(source, m_config, modeId, targetBackend, m_config.language, false);
}

void Backend::deleteHistory(int index) {
    if (index < 0 || index >= m_history.size())
        return;
    m_history.removeAt(index);
    persistHistory();
    emit historyChanged();
    if (m_history.isEmpty())
        setSelectedHistoryIndex(-1);
    else if (m_selectedHistoryIndex >= m_history.size())
        setSelectedHistoryIndex(static_cast<int>(m_history.size()) - 1);
}

void Backend::clearHistory() {
    if (m_history.isEmpty())
        return;
    m_history.clear();
    persistHistory();
    emit historyChanged();
    setSelectedHistoryIndex(-1);
}

void Backend::resetUsage() {
    m_lastOwnWriteMs = QDateTime::currentMSecsSinceEpoch();
    m_store.resetUsage();
    armWatchers();
    m_usage.clear();
    emit usageChanged();
}

void Backend::processTestText(const QString &text, const QString &modeId, const QString &backendOverride) {
    if (m_busy || m_recording || text.trimmed().isEmpty())
        return;
    const QString targetBackend = backendOverride.isEmpty()
                                      ? (m_config.postProcessBackend == QLatin1String("none")
                                             ? QStringLiteral("agy")
                                             : m_config.postProcessBackend)
                                      : backendOverride;
    setStatus(false, true, QStringLiteral("processing"), targetBackend);
    m_lastRunWasPaste = false;
    m_pipeline.runTextPipeline(text, m_config, modeId, targetBackend, m_config.language, false);
}

void Backend::persistConfig() {
    m_lastOwnWriteMs = QDateTime::currentMSecsSinceEpoch();
    m_store.saveConfig(m_config);
    QFile cfgFile(m_store.configPath());
    if (cfgFile.open(QIODevice::ReadOnly))
        m_lastConfigBytes = cfgFile.readAll();
    armWatchers();
}

void Backend::persistHistory() {
    m_lastOwnWriteMs = QDateTime::currentMSecsSinceEpoch();
    m_store.saveHistory(m_history);
    armWatchers();
}

void Backend::armWatchers() {
    const QStringList dirs = {m_store.configDir(), m_store.dataDir()};
    for (const QString &dir : dirs) {
        if (QDir(dir).exists() && !m_watcher.directories().contains(dir))
            m_watcher.addPath(dir);
    }
    const QStringList files = {m_store.configPath(), m_store.historyPath(), m_store.usagePath()};
    for (const QString &file : files) {
        if (QFileInfo::exists(file) && !m_watcher.files().contains(file))
            m_watcher.addPath(file);
    }
}

void Backend::reloadFromDisk() {
    armWatchers();
    QByteArray currentConfigBytes;
    QFile cfgFile(m_store.configPath());
    if (cfgFile.open(QIODevice::ReadOnly))
        currentConfigBytes = cfgFile.readAll();
    if (currentConfigBytes != m_lastConfigBytes) {
        m_lastConfigBytes = currentConfigBytes;
        m_config = m_store.loadConfig();
        emit configChanged();
    }

    m_history = m_store.loadHistory();
    emit historyChanged();
    if (m_history.isEmpty())
        setSelectedHistoryIndex(-1);
    else if (m_selectedHistoryIndex < 0 || m_selectedHistoryIndex >= m_history.size())
        setSelectedHistoryIndex(0);

    m_usage = m_store.loadUsage();
    emit usageChanged();
}

void Backend::setStatus(bool recording, bool busy, const QString &phase, const QString &detail,
                        const QString &error) {
    m_recording = recording;
    m_busy = busy;
    m_statusPhase = phase;
    m_statusDetail = detail;
    m_errorMessage = error;
    emit statusChanged();
}

void Backend::handlePipelineFinished(const PipelineResult &result) {
    if (!m_activeWavPath.isEmpty()) {
        QFile::remove(m_activeWavPath);
        m_activeWavPath.clear();
    }

    const bool isGuiBin = QFileInfo(QCoreApplication::applicationFilePath()).fileName() == QLatin1String("vox");

    if (result.ok) {
        HistoryEntry entry;
        entry.id = QUuid::createUuid().toString(QUuid::Id128).left(12);
        entry.timestamp = QDateTime::currentDateTime().toString(Qt::ISODate);
        entry.durationMs = result.durationMs;
        entry.modeId = result.modeId;
        entry.modeName = result.modeName;
        entry.language = result.language;
        entry.transcriptionBackend = result.transcriptionBackend;
        entry.postProcessBackend = result.postProcessBackend;
        entry.rawText = result.rawText;
        entry.finalText = result.finalText;
        entry.usages = result.usages;

        m_history.prepend(entry);
        while (m_history.size() > 500)
            m_history.removeLast();
        persistHistory();
        emit historyChanged();
        if (!result.usages.isEmpty()) {
            m_lastOwnWriteMs = QDateTime::currentMSecsSinceEpoch();
            m_store.recordUsage(result.usages);
            armWatchers();
            m_usage = m_store.loadUsage();
            emit usageChanged();
        }
        setSelectedHistoryIndex(0);
        setStatus(false, false, QStringLiteral("idle"));

        if (isGuiBin) {
            if (m_config.borderGlow) {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("done"));
            } else {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("hide"));
            }
        }
        if (m_lastRunWasPaste && m_config.notifyOnEvents && !m_config.borderGlow)
            m_pipeline.sendNotification(QStringLiteral("Vox"), Pipeline::compactPreview(result.finalText, 90), 3000);
    } else {
        setStatus(false, false, QStringLiteral("error"), {}, result.error);
        if (isGuiBin) {
            if (m_config.borderGlow) {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("error"), activeModeName(), result.error, 4500);
            } else {
                Pipeline::setGlowState(m_store, m_config, QCoreApplication::applicationFilePath(),
                                       QStringLiteral("hide"));
            }
        }
        if (m_config.notifyOnEvents && !m_config.borderGlow)
            m_pipeline.sendNotification(QStringLiteral("Vox"), result.error, 6000);
    }
    m_lastRunWasPaste = false;
}

void Backend::handleIpcCommand(const QString &command) {
    if (command == QLatin1String("toggle")) {
        if (m_waitingForSilence) {
            m_silenceWatchTimer.stop();
            m_waitingForSilence = false;
        }
        toggleRecording();
    } else if (command == QLatin1String("start")) {
        if (m_waitingForSilence) {
            m_silenceWatchTimer.stop();
            m_waitingForSilence = false;
            toggleRecording();
        } else if (!m_recording && !m_busy) {
            toggleRecording();
        }
    } else if (command == QLatin1String("stop")) {
        if (!m_recording)
            return;
        if (m_waitingForSilence) {
            m_silenceWatchTimer.stop();
            m_waitingForSilence = false;
            toggleRecording();
            return;
        }
        const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - m_recordingStartedMs;
        if (Pipeline::isLikelyHardwareHoldTimeout(elapsed, m_activeWavPath)) {
            // Apple keyboard controller releases held keys around ~9.3-9.5s while the
            // user is still speaking; keep recording until 1.2s of silence or a tap.
            m_waitingForSilence = true;
            m_silentStreakMs = 0;
            m_silenceWatchTimer.start();
            return;
        }
        toggleRecording();
    } else if (command == QLatin1String("cancel")) {
        cancelOperation();
    } else if (command == QLatin1String("open")) {
        emit raiseRequested();
    }
}
