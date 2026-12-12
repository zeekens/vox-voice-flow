#include "cli.h"

#include "agyworker.h"
#include "pipeline.h"
#include "store.h"
#ifdef VOX_HAS_TRAY
#include "wintray.h"
#endif

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalServer>
#include <QLocalSocket>
#include <QLockFile>
#include <QTextStream>
#include <QThread>
#include <QTimer>
#include <QUuid>

#include <cstdio>

namespace {

void printJson(const QJsonObject &obj) {
    QTextStream out(stdout);
    out << QString::fromUtf8(QJsonDocument(obj).toJson(QJsonDocument::Indented));
}

void printJson(const QJsonArray &arr) {
    QTextStream out(stdout);
    out << QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Indented));
}

void printHelp() {
    QTextStream out(stdout);
    out << "Vox — Omarchy dictation powered by Antigravity CLI (agy) and Codex CLI\n\n"
        << "Usage:\n"
        << "  vox [open]                       Open the Vox desktop window\n"
        << "  vox toggle [options]             Toggle recording (uses GUI if open, else headless)\n"
        << "  vox start [--json]               Start recording\n"
        << "  vox stop [options]               Stop recording and transcribe\n"
        << "  vox cancel [--json]              Cancel active recording\n"
        << "  vox status [--json]              Show current state and backend config\n"
        << "  vox transcribe <file> [options]  Transcribe an audio file\n"
        << "  vox process <text|-> [options]   Process text with a prompt mode\n"
        << "  vox modes [--json]               List available modes\n"
        << "  vox history [--limit N] [--json] Show recent dictation history\n"
        << "  vox usage [--reset] [--json]     Show or reset per-model token usage\n"
        << "  vox set <key> <value> [--json]   Update config (stt, post, language, mode, openai-key, ...)\n"
        << "  vox worker                       Run persistent warm agy worker\n"
        << "  vox glow [--phase state]         Show cyberpunk border glow overlay\n\n"
        << "Options:\n"
        << "  --mode ID                        Override prompt mode id\n"
        << "  --backend agy|codex|none         Override post-process backend (for process)\n"
        << "  --language auto|en|sv            Override language\n"
        << "  --paste / --no-paste             Control clipboard copy and auto-paste\n"
        << "  --limit N                        Number of history entries (default 20)\n"
        << "  --json                           Print machine-readable JSON\n"
        << "  -h, --help                       Show this help\n"
        << "  -v, --version                    Show version\n";
}

bool sendIpc(const QString &socketPath, const QString &command) {
    QLocalSocket socket;
    socket.connectToServer(socketPath);
    if (!socket.waitForConnected(200))
        return false;
    socket.write(command.toUtf8() + "\n");
    socket.flush();
    socket.waitForReadyRead(1000);
    socket.disconnectFromServer();
    return true;
}

bool isIpcListening(const QString &socketPath) {
    QLocalSocket socket;
    socket.connectToServer(socketPath);
    if (!socket.waitForConnected(150))
        return false;
    socket.disconnectFromServer();
    return true;
}

bool acquireRecordingLock(const Store &store, QLockFile &lock) {
    QDir().mkpath(store.runtimeDir());
    lock.setStaleLockTime(5000);
    return lock.tryLock(3000);
}

bool hasLiveHeadlessRecording(const Store &store, RecordingState *out) {
    const RecordingState rec = Pipeline::readRecordingState(store.recordingStatePath());
    if (rec.valid() && Pipeline::isRecordingProcessAlive(rec)) {
        if (out)
            *out = rec;
        return true;
    }
    if (rec.valid()) {
        QFile::remove(rec.wavPath);
        Pipeline::clearRecordingState(store.recordingStatePath());
    }
    if (out)
        *out = RecordingState{};
    return false;
}

struct CliOptions {
    QString command;
    QString positional;
    QString modeId;
    QString backend;
    QString language;
    int limit = 20;
    bool json = false;
    bool reset = false;
    bool hasPasteFlag = false;
    bool pasteValue = true;
    bool help = false;
    bool version = false;
    QString error;
};

CliOptions parseArgs(const QStringList &args) {
    CliOptions opts;
    if (args.size() < 2) {
        opts.help = true;
        return opts;
    }

    opts.command = args[1];
    if (opts.command == QLatin1String("-h") || opts.command == QLatin1String("--help")
        || opts.command == QLatin1String("help")) {
        opts.help = true;
        return opts;
    }
    if (opts.command == QLatin1String("-v") || opts.command == QLatin1String("--version")) {
        opts.version = true;
        return opts;
    }

    for (int i = 2; i < args.size(); ++i) {
        const QString &a = args[i];
        if (a == QLatin1String("--json")) {
            opts.json = true;
        } else if (a == QLatin1String("--reset")) {
            opts.reset = true;
        } else if (a == QLatin1String("--paste")) {
            opts.hasPasteFlag = true;
            opts.pasteValue = true;
        } else if (a == QLatin1String("--no-paste")) {
            opts.hasPasteFlag = true;
            opts.pasteValue = false;
        } else if (a == QLatin1String("--mode")) {
            if (i + 1 >= args.size()) {
                opts.error = QStringLiteral("Missing value for --mode");
                return opts;
            }
            opts.modeId = args[++i];
        } else if (a == QLatin1String("--backend")) {
            if (i + 1 >= args.size()) {
                opts.error = QStringLiteral("Missing value for --backend");
                return opts;
            }
            opts.backend = args[++i];
        } else if (a == QLatin1String("--language")) {
            if (i + 1 >= args.size()) {
                opts.error = QStringLiteral("Missing value for --language");
                return opts;
            }
            opts.language = args[++i];
        } else if (a == QLatin1String("--limit")) {
            if (i + 1 >= args.size()) {
                opts.error = QStringLiteral("Missing value for --limit");
                return opts;
            }
            bool ok = false;
            opts.limit = args[++i].toInt(&ok);
            if (!ok || opts.limit <= 0) {
                opts.error = QStringLiteral("Invalid value for --limit");
                return opts;
            }
        } else if (a == QLatin1String("-h") || a == QLatin1String("--help")) {
            opts.help = true;
            return opts;
        } else if (a.startsWith(QLatin1Char('-')) && a != QLatin1String("-")) {
            opts.error = QStringLiteral("Unknown option: ") + a;
            return opts;
        } else if (opts.positional.isEmpty()) {
            opts.positional = a;
        } else {
            opts.positional += QLatin1Char(' ') + a;
        }
    }
    return opts;
}

QJsonObject resultToJson(const PipelineResult &result) {
    QJsonObject obj;
    obj.insert(QStringLiteral("ok"), result.ok);
    obj.insert(QStringLiteral("modeId"), result.modeId);
    obj.insert(QStringLiteral("modeName"), result.modeName);
    obj.insert(QStringLiteral("language"), result.language);
    obj.insert(QStringLiteral("transcriptionBackend"), result.transcriptionBackend);
    obj.insert(QStringLiteral("postProcessBackend"), result.postProcessBackend);
    obj.insert(QStringLiteral("durationMs"), result.durationMs);
    obj.insert(QStringLiteral("rawText"), result.rawText);
    obj.insert(QStringLiteral("finalText"), result.finalText);
    if (!result.usages.isEmpty()) {
        qint64 totalTokens = 0;
        QJsonArray uArr;
        for (const TokenUsage &u : result.usages) {
            const qint64 uTot = u.totalTokens > 0 ? u.totalTokens : (u.inputTokens + u.outputTokens);
            totalTokens += uTot;
            QJsonObject uObj;
            uObj.insert(QStringLiteral("backend"), u.backend);
            uObj.insert(QStringLiteral("model"), u.model);
            uObj.insert(QStringLiteral("inputTokens"), u.inputTokens);
            uObj.insert(QStringLiteral("audioInputTokens"), u.audioInputTokens);
            uObj.insert(QStringLiteral("textInputTokens"), u.textInputTokens);
            uObj.insert(QStringLiteral("outputTokens"), u.outputTokens);
            uObj.insert(QStringLiteral("totalTokens"), uTot);
            uObj.insert(QStringLiteral("audioSeconds"), u.audioSeconds);
            uArr.append(uObj);
        }
        obj.insert(QStringLiteral("totalTokens"), totalTokens);
        obj.insert(QStringLiteral("usages"), uArr);
    }
    if (!result.error.isEmpty())
        obj.insert(QStringLiteral("error"), result.error);
    return obj;
}

int executeStopAndTranscribe(QCoreApplication &app, const Store &store, const AppConfig &config,
                             const CliOptions &opts, const RecordingState &state) {
    QString stopErr;
    Pipeline::stopDetachedRecorder(state, &stopErr);

    const int durationMs = static_cast<int>(
        qMax<qint64>(0, QDateTime::currentMSecsSinceEpoch() - state.startedAtMs));
    const QFileInfo wavInfo(state.wavPath);
    if (!wavInfo.exists() || wavInfo.size() <= 44) {
        QFile::remove(state.wavPath);
        const QString err = stopErr.isEmpty() ? QStringLiteral("No audio was recorded.") : stopErr;
        if (config.borderGlow) {
            Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("error"),
                                   Store::findMode(config, config.activeModeId).name, err, 4500);
        } else if (config.notifyOnEvents) {
            Pipeline notifier;
            notifier.sendNotification(QStringLiteral("Vox"), err, 6000);
        }
        if (opts.json)
            printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
        else
            QTextStream(stderr) << err << "\n";
        return 1;
    }

    ToolPaths tools;
    tools.workerSocketPath = store.workerSocketPath();
    tools.workerRuntimeDir = store.runtimeDir();
    Pipeline pipeline(tools);
    const QString activeModeName = Store::findMode(config, opts.modeId.isEmpty() ? config.activeModeId : opts.modeId).name;
    Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("transcribing"),
                           activeModeName);
    if (config.notifyOnEvents && !config.borderGlow)
        pipeline.sendNotification(QStringLiteral("Vox"), QStringLiteral("Transcribing..."), 0);

    const bool doPaste = opts.hasPasteFlag ? opts.pasteValue : config.autoPaste;
    PipelineResult captured;
    bool finished = false;
    QObject::connect(&pipeline, &Pipeline::finished, &app, [&](const PipelineResult &res) {
        captured = res;
        finished = true;
        app.quit();
    });

    pipeline.runAudioPipeline(state.wavPath, config, opts.modeId, opts.language, doPaste, durationMs);
    if (!finished)
        app.exec();
    QFile::remove(state.wavPath);

    if (!captured.ok) {
        if (config.borderGlow) {
            Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(),
                                   QStringLiteral("error"), activeModeName, captured.error, 4500);
        } else {
            Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("hide"));
            if (config.notifyOnEvents)
                pipeline.sendNotification(QStringLiteral("Vox"), captured.error, 6000);
        }
        if (opts.json)
            printJson(resultToJson(captured));
        else
            QTextStream(stderr) << captured.error << "\n";
        return 1;
    }

    HistoryEntry entry;
    entry.id = QUuid::createUuid().toString(QUuid::Id128).left(12);
    entry.timestamp = QDateTime::currentDateTime().toString(Qt::ISODate);
    entry.durationMs = captured.durationMs;
    entry.modeId = captured.modeId;
    entry.modeName = captured.modeName;
    entry.language = captured.language;
    entry.transcriptionBackend = captured.transcriptionBackend;
    entry.postProcessBackend = captured.postProcessBackend;
    entry.rawText = captured.rawText;
    entry.finalText = captured.finalText;
    entry.usages = captured.usages;
    store.appendHistory(entry);
    store.recordUsage(captured.usages);

    if (config.borderGlow) {
        Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("done"));
    } else {
        Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("hide"));
        if (config.notifyOnEvents) {
            pipeline.sendNotification(QStringLiteral("Vox"), Pipeline::compactPreview(captured.finalText, 90), 3000);
        }
    }

    if (opts.json)
        printJson(resultToJson(captured));
    else
        QTextStream(stdout) << captured.finalText << "\n";
    return 0;
}

} // namespace

bool isCliInvocation(int argc, char *argv[]) {
    if (argc <= 1)
        return false;
    const QString arg1 = QString::fromLocal8Bit(argv[1]);
    return arg1 != QLatin1String("open") && arg1 != QLatin1String("--tray");
}

int runCli(int argc, char *argv[]) {
    QCoreApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("vox"));
    app.setApplicationVersion(QStringLiteral("0.2.0"));

#ifdef Q_OS_WIN
    if (argc >= 3 && QString::fromLocal8Bit(argv[1]) == QLatin1String("--headless-rec")) {
        const QString wavPath = QString::fromLocal8Bit(argv[2]);
        Pipeline recPipeline;
        QLocalServer stopServer;
        stopServer.setSocketOptions(QLocalServer::UserAccessOption);
        const QString pipeName = Pipeline::headlessRecStopPipeName(app.applicationPid());
        QLocalServer::removeServer(pipeName);
        stopServer.listen(pipeName);
        QObject::connect(&stopServer, &QLocalServer::newConnection, &app, [&]() {
            while (QLocalSocket *c = stopServer.nextPendingConnection()) {
                QObject::connect(c, &QLocalSocket::readyRead, c, [&recPipeline, c]() {
                    if (c->readAll().contains("stop")) {
                        recPipeline.stopRecording();
                        c->disconnectFromServer();
                    }
                });
                QObject::connect(c, &QLocalSocket::disconnected, c, &QObject::deleteLater);
            }
        });
        int exitCode = 0;
        QObject::connect(&recPipeline, &Pipeline::recordingStopped, &app, [&app](const QString &, int) {
            app.quit();
        });
        QObject::connect(&recPipeline, &Pipeline::recordingFailed, &app, [&](const QString &err) {
            QTextStream(stderr) << err << "\n";
            exitCode = 1;
            app.quit();
        });
        QTimer::singleShot(0, &app, [&recPipeline, wavPath]() {
            const Store store;
            recPipeline.startRecording(wavPath, store.loadConfig().borderGlow ? store.glowSocketPath() : QString());
        });
        QTimer::singleShot(180000, &app, [&recPipeline]() { recPipeline.stopRecording(); });
        app.exec();
        return exitCode;
    }
#endif

    const CliOptions opts = parseArgs(app.arguments());
    if (opts.help) {
        printHelp();
        return 0;
    }
    if (opts.version) {
        QTextStream(stdout) << "vox 0.2.0\n";
        return 0;
    }
    if (!opts.error.isEmpty()) {
        QTextStream(stderr) << opts.error << "\n";
        return 1;
    }

    Store store;
    const AppConfig config = store.loadConfig();

    if (opts.command == QLatin1String("worker")) {
        AgyWorker worker(store.workerSocketPath(), store.runtimeDir());
        if (!worker.start(config.agyModel))
            return 0;
        QObject::connect(&worker, &AgyWorker::idleShutdown, &app, &QCoreApplication::quit);
        return app.exec();
    }

    if (opts.command == QLatin1String("status")) {
        const RecordingState rec = Pipeline::readRecordingState(store.recordingStatePath());
        const bool recAlive = Pipeline::isRecordingProcessAlive(rec);
        const bool guiRunning = isIpcListening(store.socketPath());
        const bool workerRunning = isIpcListening(store.workerSocketPath());
        const bool openaiKeyConfigured = !config.openaiApiKey.trimmed().isEmpty()
                                         || !qEnvironmentVariable("OPENAI_API_KEY").trimmed().isEmpty();
        const bool geminiKeyConfigured = !config.geminiApiKey.trimmed().isEmpty()
                                         || !qEnvironmentVariable("GEMINI_API_KEY").trimmed().isEmpty()
                                         || !qEnvironmentVariable("GOOGLE_API_KEY").trimmed().isEmpty();
        const QList<HistoryEntry> hist = store.loadHistory();
        if (opts.json) {
            QJsonObject obj;
            obj.insert(QStringLiteral("recording"), recAlive);
            obj.insert(QStringLiteral("pid"), recAlive ? rec.pid : 0);
            obj.insert(QStringLiteral("guiRunning"), guiRunning);
            obj.insert(QStringLiteral("warmWorkerRunning"), workerRunning);
            obj.insert(QStringLiteral("activeModeId"), config.activeModeId);
            obj.insert(QStringLiteral("activeModeName"), Store::findMode(config, config.activeModeId).name);
            obj.insert(QStringLiteral("language"), config.language);
            obj.insert(QStringLiteral("transcriptionBackend"), config.transcriptionBackend);
            obj.insert(QStringLiteral("postProcessBackend"), config.postProcessBackend);
            obj.insert(QStringLiteral("openaiModel"), config.openaiModel);
            obj.insert(QStringLiteral("openaiKeyConfigured"), openaiKeyConfigured);
            obj.insert(QStringLiteral("geminiModel"), config.geminiModel);
            obj.insert(QStringLiteral("geminiKeyConfigured"), geminiKeyConfigured);
            obj.insert(QStringLiteral("borderGlow"), config.borderGlow);
            obj.insert(QStringLiteral("glowIntensity"), config.glowIntensity);
            obj.insert(QStringLiteral("glowInset"), config.glowInset);
            obj.insert(QStringLiteral("glowTopMargin"), config.glowTopMargin);
            obj.insert(QStringLiteral("glowBottomMargin"), config.glowBottomMargin);
            obj.insert(QStringLiteral("glowCornerRadius"), config.glowCornerRadius);
            obj.insert(QStringLiteral("glowBorderScale"), config.glowBorderScale);
            obj.insert(QStringLiteral("glowOrbitSpeed"), config.glowOrbitSpeed);
            obj.insert(QStringLiteral("glowFadeMs"), config.glowFadeMs);
            obj.insert(QStringLiteral("autoPaste"), config.autoPaste);
            obj.insert(QStringLiteral("pttKey"), config.pttKey);
            obj.insert(QStringLiteral("pttKey2"), config.pttKey2);
            obj.insert(QStringLiteral("toggleHotkey"), config.toggleHotkey);
            obj.insert(QStringLiteral("openHotkey"), config.openHotkey);
            obj.insert(QStringLiteral("launchAtStartup"), config.launchAtStartup);
            obj.insert(QStringLiteral("historyCount"), static_cast<int>(hist.size()));
            printJson(obj);
        } else {
            QTextStream(stdout)
                << "State: " << (recAlive ? "recording" : "idle") << "\n"
                << "GUI: " << (guiRunning ? "running" : "closed") << "\n"
                << "Warm worker: " << (workerRunning ? "running" : "idle") << "\n"
                << "Mode: " << Store::findMode(config, config.activeModeId).name << " (" << config.activeModeId
                << ")\n"
                << "Language: " << config.language << "\n"
                << "Backends: " << config.transcriptionBackend << " -> " << config.postProcessBackend << "\n"
                << "OpenAI key: " << (openaiKeyConfigured ? "configured" : "not set") << "\n"
                << "Gemini key: " << (geminiKeyConfigured ? "configured" : "not set") << "\n"
                << "Border glow: " << (config.borderGlow ? "on" : "off") << " ("
                << qRound(config.glowIntensity * 100.0) << "%)\n";
        }
        return 0;
    }

    if (opts.command == QLatin1String("set")) {
        const QStringList cliArgs = app.arguments();
        QStringList rawPos;
        for (int i = 2; i < cliArgs.size(); ++i) {
            const QString &a = cliArgs.at(i);
            if (a != QLatin1String("--json"))
                rawPos << a;
        }
        if (rawPos.size() < 2) {
            const QString err = QStringLiteral(
                "Usage: vox set <stt|post|language|mode|openai-key|openai-model|openai-url|gemini-key|gemini-model|"
                "agy-model|codex-model|glow|glow-intensity|glow-inset|glow-top-margin|glow-bottom-margin|"
                "glow-corner|glow-thickness|glow-orbit|"
                "glow-fade|auto-paste|ptt-key|ptt-key-2|toggle-hotkey|open-hotkey|launch-at-startup> <value>");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }
        const QString key = rawPos[0];
        const QString val = rawPos.mid(1).join(QLatin1Char(' '));
        AppConfig updated = config;
        if (key == QLatin1String("stt")) {
            if (val != QLatin1String("gemini") && val != QLatin1String("openai") && val != QLatin1String("agy")
                && val != QLatin1String("superwhisper") && val != QLatin1String("custom")) {
                QTextStream(stderr) << "Invalid stt backend: " << val << "\n";
                return 1;
            }
            updated.transcriptionBackend = val;
        } else if (key == QLatin1String("post")) {
            if (val != QLatin1String("none") && val != QLatin1String("gemini")
                && val != QLatin1String("agy") && val != QLatin1String("codex")) {
                QTextStream(stderr) << "Invalid post backend: " << val << "\n";
                return 1;
            }
            updated.postProcessBackend = val;
        } else if (key == QLatin1String("language")) {
            if (val != QLatin1String("auto") && val != QLatin1String("en") && val != QLatin1String("sv")) {
                QTextStream(stderr) << "Invalid language: " << val << "\n";
                return 1;
            }
            updated.language = val;
        } else if (key == QLatin1String("mode")) {
            updated.activeModeId = Store::findMode(updated, val).id;
        } else if (key == QLatin1String("openai-key")) {
            updated.openaiApiKey = val.trimmed();
        } else if (key == QLatin1String("openai-model")) {
            updated.openaiModel = val.trimmed();
        } else if (key == QLatin1String("openai-url")) {
            updated.openaiBaseUrl = val.trimmed();
        } else if (key == QLatin1String("gemini-key")) {
            updated.geminiApiKey = val.trimmed();
        } else if (key == QLatin1String("gemini-model")) {
            updated.geminiModel = val.trimmed();
        } else if (key == QLatin1String("agy-model")) {
            updated.agyModel = val.trimmed();
        } else if (key == QLatin1String("codex-model")) {
            updated.codexModel = val.trimmed();
        } else if (key == QLatin1String("glow")) {
            updated.borderGlow = (val == QLatin1String("true") || val == QLatin1String("1") || val == QLatin1String("on"));
        } else if (key == QLatin1String("glow-intensity")) {
            bool ok = false;
            double parsed = val.trimmed().remove(QLatin1Char('%')).toDouble(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-intensity: " << val << "\n";
                return 1;
            }
            if (parsed > 1.0)
                parsed /= 100.0;
            updated.glowIntensity = qBound(0.10, parsed, 1.00);
        } else if (key == QLatin1String("glow-inset")) {
            bool ok = false;
            const double parsed = val.trimmed().toDouble(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-inset: " << val << "\n";
                return 1;
            }
            updated.glowInset = qBound(0.0, parsed, 40.0);
        } else if (key == QLatin1String("glow-top-margin") || key == QLatin1String("glow-bottom-margin")) {
            bool ok = false;
            const int parsed = val.trimmed().toInt(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid " << key << "\n";
                return 1;
            }
            int &margin = key == QLatin1String("glow-top-margin") ? updated.glowTopMargin : updated.glowBottomMargin;
            margin = qBound(0, parsed, AppConfig::maxGlowMargin);
        } else if (key == QLatin1String("glow-corner")) {
            bool ok = false;
            const double parsed = val.trimmed().toDouble(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-corner: " << val << "\n";
                return 1;
            }
            updated.glowCornerRadius = qBound(0.0, parsed, 120.0);
        } else if (key == QLatin1String("glow-thickness")) {
            bool ok = false;
            double parsed = val.trimmed().remove(QLatin1Char('%')).toDouble(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-thickness: " << val << "\n";
                return 1;
            }
            if (parsed > 2.0)
                parsed /= 100.0;
            updated.glowBorderScale = qBound(0.30, parsed, 1.30);
        } else if (key == QLatin1String("glow-orbit")) {
            bool ok = false;
            const double parsed = val.trimmed().toDouble(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-orbit: " << val << "\n";
                return 1;
            }
            updated.glowOrbitSpeed = qBound(0.05, parsed, 1.50);
        } else if (key == QLatin1String("glow-fade")) {
            bool ok = false;
            const int parsed = val.trimmed().toInt(&ok);
            if (!ok) {
                QTextStream(stderr) << "Invalid glow-fade: " << val << "\n";
                return 1;
            }
            updated.glowFadeMs = qBound(200, parsed, 2500);
        } else if (key == QLatin1String("auto-paste")) {
            updated.autoPaste = (val == QLatin1String("true") || val == QLatin1String("1") || val == QLatin1String("on"));
        } else if (key == QLatin1String("ptt-key")) {
            const QString normalized = val.trimmed().toLower();
            if (!Store::allowedPttKeys().contains(normalized)) {
                QTextStream(stderr) << "Invalid ptt-key: " << val << "\n";
                return 1;
            }
            updated.pttKey = normalized;
        } else if (key == QLatin1String("ptt-key-2")) {
            const QString normalized = val.trimmed().toLower();
            if (!Store::allowedPttKeys().contains(normalized)) {
                QTextStream(stderr) << "Invalid ptt-key-2: " << val << "\n";
                return 1;
            }
            updated.pttKey2 = normalized;
        } else if (key == QLatin1String("toggle-hotkey")) {
            const QString normalized = Store::normalizeHotkeyCombo(val, QString());
            if (normalized.isEmpty()) {
                QTextStream(stderr) << "Invalid toggle-hotkey: " << val << "\n";
                return 1;
            }
            updated.toggleHotkey = normalized;
        } else if (key == QLatin1String("open-hotkey")) {
            const QString normalized = Store::normalizeHotkeyCombo(val, QString());
            if (normalized.isEmpty()) {
                QTextStream(stderr) << "Invalid open-hotkey: " << val << "\n";
                return 1;
            }
            updated.openHotkey = normalized;
        } else if (key == QLatin1String("launch-at-startup")) {
            updated.launchAtStartup = (val == QLatin1String("true") || val == QLatin1String("1") || val == QLatin1String("on"));
#ifdef VOX_HAS_TRAY
            WinTray::setLaunchAtStartup(updated.launchAtStartup, QCoreApplication::applicationFilePath());
#endif
        } else {
            QTextStream(stderr) << "Unknown setting key: " << key << "\n";
            return 1;
        }

        QString saveErr;
        if (!store.saveConfig(updated, &saveErr)) {
            QTextStream(stderr) << saveErr << "\n";
            return 1;
        }
        if (key == QLatin1String("glow") && !updated.borderGlow) {
            Pipeline::setGlowState(store, updated, QCoreApplication::applicationFilePath(),
                                   QStringLiteral("hide"));
        }
        if (opts.json)
            printJson({{QStringLiteral("ok"), true}, {QStringLiteral("key"), key}});
        else
            QTextStream(stdout) << "Updated " << key << ".\n";
        return 0;
    }

    if (opts.command == QLatin1String("modes")) {
        if (opts.json) {
            QJsonArray arr;
            for (const Mode &m : config.modes) {
                QJsonObject obj;
                obj.insert(QStringLiteral("id"), m.id);
                obj.insert(QStringLiteral("name"), m.name);
                obj.insert(QStringLiteral("prompt"), m.prompt);
                obj.insert(QStringLiteral("builtin"), m.builtin);
                obj.insert(QStringLiteral("active"), m.id == config.activeModeId);
                arr.append(obj);
            }
            printJson(arr);
        } else {
            QTextStream out(stdout);
            for (const Mode &m : config.modes)
                out << (m.id == config.activeModeId ? "* " : "  ") << m.id << "\t" << m.name << "\n";
        }
        return 0;
    }

    if (opts.command == QLatin1String("usage")) {
        if (opts.reset) {
            QString resetErr;
            if (!store.resetUsage(&resetErr)) {
                QTextStream(stderr) << resetErr << "\n";
                return 1;
            }
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("reset"), true}});
            else
                QTextStream(stdout) << "Token usage reset.\n";
            return 0;
        }
        const QList<ModelUsageStats> stats = store.loadUsage();
        qint64 totalTokens = 0;
        qint64 totalInput = 0;
        qint64 totalOutput = 0;
        qint64 totalReq = 0;
        for (const ModelUsageStats &s : stats) {
            totalTokens += s.totalTokens;
            totalInput += s.inputTokens;
            totalOutput += s.outputTokens;
            totalReq += s.requests;
        }
        if (opts.json) {
            QJsonArray arr;
            for (const ModelUsageStats &s : stats) {
                QJsonObject obj;
                obj.insert(QStringLiteral("backend"), s.backend);
                obj.insert(QStringLiteral("model"), s.model);
                obj.insert(QStringLiteral("requests"), s.requests);
                obj.insert(QStringLiteral("inputTokens"), s.inputTokens);
                obj.insert(QStringLiteral("audioInputTokens"), s.audioInputTokens);
                obj.insert(QStringLiteral("textInputTokens"), s.textInputTokens);
                obj.insert(QStringLiteral("outputTokens"), s.outputTokens);
                obj.insert(QStringLiteral("totalTokens"), s.totalTokens);
                obj.insert(QStringLiteral("audioSeconds"), s.audioSeconds);
                obj.insert(QStringLiteral("lastUsed"), s.lastUsed);
                arr.append(obj);
            }
            QJsonObject root;
            root.insert(QStringLiteral("totalTokens"), totalTokens);
            root.insert(QStringLiteral("totalInputTokens"), totalInput);
            root.insert(QStringLiteral("totalOutputTokens"), totalOutput);
            root.insert(QStringLiteral("totalRequests"), totalReq);
            root.insert(QStringLiteral("models"), arr);
            printJson(root);
        } else {
            QTextStream out(stdout);
            out << "Total tokens: " << totalTokens << " (in: " << totalInput << ", out: " << totalOutput
                << ", requests: " << totalReq << ")\n";
            for (const ModelUsageStats &s : stats) {
                out << "  " << s.model << " [" << s.backend << "]: " << s.totalTokens << " tokens (" << s.inputTokens
                    << " in / " << s.outputTokens << " out, " << s.requests << " req";
                if (s.audioSeconds > 0.0)
                    out << ", " << QString::number(s.audioSeconds, 'f', 1) << "s audio";
                out << ")\n";
            }
        }
        return 0;
    }

    if (opts.command == QLatin1String("history")) {
        const QList<HistoryEntry> hist = store.loadHistory();
        const int count = qMin<int>(opts.limit, hist.size());
        if (opts.json) {
            QJsonArray arr;
            for (int i = 0; i < count; ++i) {
                const HistoryEntry &e = hist[i];
                QJsonObject obj;
                obj.insert(QStringLiteral("id"), e.id);
                obj.insert(QStringLiteral("timestamp"), e.timestamp);
                obj.insert(QStringLiteral("modeId"), e.modeId);
                obj.insert(QStringLiteral("modeName"), e.modeName);
                obj.insert(QStringLiteral("language"), e.language);
                obj.insert(QStringLiteral("transcriptionBackend"), e.transcriptionBackend);
                obj.insert(QStringLiteral("postProcessBackend"), e.postProcessBackend);
                obj.insert(QStringLiteral("rawText"), e.rawText);
                obj.insert(QStringLiteral("finalText"), e.finalText);
                arr.append(obj);
            }
            printJson(arr);
        } else {
            QTextStream out(stdout);
            for (int i = 0; i < count; ++i)
                out << "[" << hist[i].timestamp << "] (" << hist[i].modeName << ") " << hist[i].finalText << "\n";
        }
        return 0;
    }

    if (opts.command == QLatin1String("toggle")) {
        const bool hasOverrides = !opts.modeId.isEmpty() || !opts.language.isEmpty() || opts.hasPasteFlag;
        QLockFile recLock(store.runtimeDir() + QStringLiteral("/vox-recording.lock"));
        if (!acquireRecordingLock(store, recLock)) {
            const QString err = QStringLiteral("Dictation state is busy; try again.");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }

        RecordingState rec;
        if (hasLiveHeadlessRecording(store, &rec)) {
            if (rec.waitingPid > 0 && Pipeline::isProcessAlive(rec.waitingPid)) {
                RecordingState updated = rec;
                updated.forceStop = true;
                Pipeline::writeRecordingState(store.recordingStatePath(), updated);
                recLock.unlock();
                if (opts.json)
                    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("stopping"), true}});
                else
                    QTextStream(stdout) << "Stopping recording.\n";
                return 0;
            }
            Pipeline::clearRecordingState(store.recordingStatePath());
            recLock.unlock();
            return executeStopAndTranscribe(app, store, config, opts, rec);
        }

        if (!hasOverrides && sendIpc(store.socketPath(), QStringLiteral("toggle"))) {
            recLock.unlock();
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("via"), QStringLiteral("gui")}});
            else
                QTextStream(stdout) << "Toggled via running Vox window.\n";
            return 0;
        }

        const QString wavPath = store.runtimeDir() + QStringLiteral("/vox-rec-")
                                + QUuid::createUuid().toString(QUuid::Id128).left(8) + QStringLiteral(".wav");
        QString startErr;
        const bool started = Pipeline::startDetachedRecording(store.recordingStatePath(), wavPath,
                                                              QStringLiteral("pw-record"), &startErr);
        recLock.unlock();
        if (!started) {
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), startErr}});
            else
                QTextStream(stderr) << startErr << "\n";
            return 1;
        }
        const QString modeName = Store::findMode(config, config.activeModeId).name;
        Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("listening"),
                               modeName);
        Pipeline::ensureWarmWorker(store, config, QCoreApplication::applicationFilePath());
        if (config.notifyOnEvents && !config.borderGlow) {
            Pipeline notifier;
            notifier.sendNotification(
                QStringLiteral("Vox"),
                QStringLiteral("Listening (%1)...").arg(modeName), 0);
        }
        if (opts.json)
            printJson({{QStringLiteral("ok"), true}, {QStringLiteral("recording"), true}, {QStringLiteral("wavPath"), wavPath}});
        else
            QTextStream(stdout) << "Recording started.\n";
        return 0;
    }

    if (opts.command == QLatin1String("start")) {
        QLockFile recLock(store.runtimeDir() + QStringLiteral("/vox-recording.lock"));
        if (!acquireRecordingLock(store, recLock)) {
            const QString err = QStringLiteral("Dictation state is busy; try again.");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }

        RecordingState rec;
        if (hasLiveHeadlessRecording(store, &rec)) {
            if (rec.waitingPid > 0 && Pipeline::isProcessAlive(rec.waitingPid)) {
                RecordingState updated = rec;
                updated.forceStop = true;
                Pipeline::writeRecordingState(store.recordingStatePath(), updated);
                recLock.unlock();
                if (opts.json)
                    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("stopping"), true}});
                else
                    QTextStream(stdout) << "Stopping recording.\n";
                return 0;
            }
            recLock.unlock();
            const QString err = QStringLiteral("Already recording.");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }

        if (sendIpc(store.socketPath(), QStringLiteral("start"))) {
            recLock.unlock();
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("via"), QStringLiteral("gui")}});
            else
                QTextStream(stdout) << "Started via running Vox window.\n";
            return 0;
        }

        const QString wavPath = store.runtimeDir() + QStringLiteral("/vox-rec-")
                                + QUuid::createUuid().toString(QUuid::Id128).left(8) + QStringLiteral(".wav");
        QString startErr;
        const bool started = Pipeline::startDetachedRecording(store.recordingStatePath(), wavPath,
                                                              QStringLiteral("pw-record"), &startErr);
        recLock.unlock();
        if (!started) {
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), startErr}});
            else
                QTextStream(stderr) << startErr << "\n";
            return 1;
        }
        const QString modeName = Store::findMode(config, config.activeModeId).name;
        Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("listening"),
                               modeName);
        Pipeline::ensureWarmWorker(store, config, QCoreApplication::applicationFilePath());
        if (config.notifyOnEvents && !config.borderGlow) {
            Pipeline notifier;
            notifier.sendNotification(
                QStringLiteral("Vox"),
                QStringLiteral("Listening (%1)...").arg(modeName), 0);
        }
        if (opts.json)
            printJson({{QStringLiteral("ok"), true}, {QStringLiteral("recording"), true}, {QStringLiteral("wavPath"), wavPath}});
        else
            QTextStream(stdout) << "Recording started.\n";
        return 0;
    }

    if (opts.command == QLatin1String("stop")) {
        const bool hasOverrides = !opts.modeId.isEmpty() || !opts.language.isEmpty() || opts.hasPasteFlag;
        QLockFile recLock(store.runtimeDir() + QStringLiteral("/vox-recording.lock"));
        if (!acquireRecordingLock(store, recLock)) {
            const QString err = QStringLiteral("Dictation state is busy; try again.");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }

        RecordingState rec;
        bool hasRec = hasLiveHeadlessRecording(store, &rec);
        if (!hasRec && !hasOverrides && sendIpc(store.socketPath(), QStringLiteral("stop"))) {
            recLock.unlock();
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("via"), QStringLiteral("gui")}});
            else
                QTextStream(stdout) << "Stopped via running Vox window.\n";
            return 0;
        }
        if (!hasRec) {
            // Handle quick press-release taps where `vox stop` wins the process race before `vox start` writes state.
            recLock.unlock();
            QThread::msleep(60);
            if (!acquireRecordingLock(store, recLock)) {
                const QString err = QStringLiteral("Dictation state is busy; try again.");
                if (opts.json)
                    printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
                else
                    QTextStream(stderr) << err << "\n";
                return 1;
            }
            hasRec = hasLiveHeadlessRecording(store, &rec);
        }
        if (!hasRec) {
            recLock.unlock();
            const QString err = QStringLiteral("No active recording.");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }
        if (rec.waitingPid > 0 && Pipeline::isProcessAlive(rec.waitingPid)) {
            rec.forceStop = true;
            Pipeline::writeRecordingState(store.recordingStatePath(), rec);
            recLock.unlock();
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("stopping"), true}});
            else
                QTextStream(stdout) << "Stopping recording.\n";
            return 0;
        }
        const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - rec.startedAtMs;
        if (Pipeline::isLikelyHardwareHoldTimeout(elapsed, rec.wavPath)) {
            rec.waitingPid = QCoreApplication::applicationPid();
            rec.forceStop = false;
            Pipeline::writeRecordingState(store.recordingStatePath(), rec);
            recLock.unlock();

            int silentStreakMs = 0;
            bool cancelled = false;
            QEventLoop waitLoop;
            QTimer poll;
            poll.setInterval(150);
            QObject::connect(&poll, &QTimer::timeout, &waitLoop, [&]() {
                const RecordingState latest = Pipeline::readRecordingState(store.recordingStatePath());
                if (!Pipeline::isRecordingProcessAlive(latest)) {
                    cancelled = true;
                    waitLoop.quit();
                    return;
                }
                if (latest.forceStop) {
                    waitLoop.quit();
                    return;
                }
                if (Pipeline::wavTailRms(latest.wavPath, 300) < 90.0)
                    silentStreakMs += 150;
                else
                    silentStreakMs = 0;

                const qint64 totalElapsed = QDateTime::currentMSecsSinceEpoch() - latest.startedAtMs;
                if (silentStreakMs >= 1200 || totalElapsed >= 120000)
                    waitLoop.quit();
            });
            poll.start();
            waitLoop.exec();
            if (cancelled)
                return 0;

            if (!acquireRecordingLock(store, recLock))
                return 1;
            if (!hasLiveHeadlessRecording(store, &rec)) {
                recLock.unlock();
                return 0;
            }
            Pipeline::clearRecordingState(store.recordingStatePath());
            recLock.unlock();
            return executeStopAndTranscribe(app, store, config, opts, rec);
        }

        Pipeline::clearRecordingState(store.recordingStatePath());
        recLock.unlock();
        return executeStopAndTranscribe(app, store, config, opts, rec);
    }

    if (opts.command == QLatin1String("cancel")) {
        QLockFile recLock(store.runtimeDir() + QStringLiteral("/vox-recording.lock"));
        if (acquireRecordingLock(store, recLock)) {
            RecordingState rec;
            if (hasLiveHeadlessRecording(store, &rec)) {
                Pipeline::clearRecordingState(store.recordingStatePath());
                recLock.unlock();
                Pipeline::stopDetachedRecorder(rec);
                if (!rec.wavPath.isEmpty())
                    QFile::remove(rec.wavPath);
                Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("hide"));
                if (config.notifyOnEvents && !config.borderGlow) {
                    Pipeline notifier;
                    notifier.sendNotification(QStringLiteral("Vox"), QStringLiteral("Cancelled"), 3000);
                }
                if (opts.json)
                    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("cancelled"), true}});
                else
                    QTextStream(stdout) << "Cancelled.\n";
                return 0;
            }
            recLock.unlock();
        }
        if (sendIpc(store.socketPath(), QStringLiteral("cancel"))) {
            if (opts.json)
                printJson({{QStringLiteral("ok"), true}, {QStringLiteral("via"), QStringLiteral("gui")}});
            else
                QTextStream(stdout) << "Cancelled.\n";
            return 0;
        }
        Pipeline::clearRecordingState(store.recordingStatePath());
        Pipeline::setGlowState(store, config, QCoreApplication::applicationFilePath(), QStringLiteral("hide"));
        if (config.notifyOnEvents && !config.borderGlow) {
            Pipeline notifier;
            notifier.sendNotification(QStringLiteral("Vox"), QStringLiteral("Cancelled"), 3000);
        }
        if (opts.json)
            printJson({{QStringLiteral("ok"), true}, {QStringLiteral("cancelled"), true}});
        else
            QTextStream(stdout) << "Cancelled.\n";
        return 0;
    }

    if (opts.command == QLatin1String("transcribe")) {
        if (opts.positional.isEmpty()) {
            const QString err = QStringLiteral("Usage: vox transcribe <audio-file>");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }
        ToolPaths tools;
        tools.workerSocketPath = store.workerSocketPath();
        tools.workerRuntimeDir = store.runtimeDir();
        Pipeline pipeline(tools);
        const bool doPaste = opts.hasPasteFlag ? opts.pasteValue : false;
        PipelineResult captured;
        bool finished = false;
        QObject::connect(&pipeline, &Pipeline::finished, &app, [&](const PipelineResult &res) {
            captured = res;
            finished = true;
            app.quit();
        });
        pipeline.runAudioPipeline(opts.positional, config, opts.modeId, opts.language, doPaste, 0);
        if (!finished)
            app.exec();

        if (!captured.ok) {
            if (opts.json)
                printJson(resultToJson(captured));
            else
                QTextStream(stderr) << captured.error << "\n";
            return 1;
        }

        HistoryEntry entry;
        entry.id = QUuid::createUuid().toString(QUuid::Id128).left(12);
        entry.timestamp = QDateTime::currentDateTime().toString(Qt::ISODate);
        entry.durationMs = captured.durationMs;
        entry.modeId = captured.modeId;
        entry.modeName = captured.modeName;
        entry.language = captured.language;
        entry.transcriptionBackend = captured.transcriptionBackend;
        entry.postProcessBackend = captured.postProcessBackend;
        entry.rawText = captured.rawText;
        entry.finalText = captured.finalText;
        entry.usages = captured.usages;
        store.appendHistory(entry);
        store.recordUsage(captured.usages);

        if (opts.json)
            printJson(resultToJson(captured));
        else
            QTextStream(stdout) << captured.finalText << "\n";
        return 0;
    }

    if (opts.command == QLatin1String("process")) {
        QString input = opts.positional;
        if (input == QLatin1String("-")) {
            QTextStream in(stdin);
            input = in.readAll();
        }
        if (input.trimmed().isEmpty()) {
            const QString err = QStringLiteral("Usage: vox process <text|->");
            if (opts.json)
                printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), err}});
            else
                QTextStream(stderr) << err << "\n";
            return 1;
        }
        ToolPaths tools;
        tools.workerSocketPath = store.workerSocketPath();
        tools.workerRuntimeDir = store.runtimeDir();
        Pipeline pipeline(tools);
        const bool doPaste = opts.hasPasteFlag ? opts.pasteValue : false;
        PipelineResult captured;
        bool finished = false;
        QObject::connect(&pipeline, &Pipeline::finished, &app, [&](const PipelineResult &res) {
            captured = res;
            finished = true;
            app.quit();
        });
        pipeline.runTextPipeline(input, config, opts.modeId, opts.backend, opts.language, doPaste);
        if (!finished)
            app.exec();

        if (!captured.ok) {
            if (opts.json)
                printJson(resultToJson(captured));
            else
                QTextStream(stderr) << captured.error << "\n";
            return 1;
        }

        HistoryEntry entry;
        entry.id = QUuid::createUuid().toString(QUuid::Id128).left(12);
        entry.timestamp = QDateTime::currentDateTime().toString(Qt::ISODate);
        entry.durationMs = captured.durationMs;
        entry.modeId = captured.modeId;
        entry.modeName = captured.modeName;
        entry.language = captured.language;
        entry.transcriptionBackend = captured.transcriptionBackend;
        entry.postProcessBackend = captured.postProcessBackend;
        entry.rawText = captured.rawText;
        entry.finalText = captured.finalText;
        entry.usages = captured.usages;
        store.appendHistory(entry);
        store.recordUsage(captured.usages);

        if (opts.json)
            printJson(resultToJson(captured));
        else
            QTextStream(stdout) << captured.finalText << "\n";
        return 0;
    }

    QTextStream(stderr) << "Unknown command: " << opts.command << "\n";
    printHelp();
    return 1;
}
