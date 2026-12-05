#include "pipeline.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QSaveFile>
#include <QThread>
#include <QTimer>

#include <cerrno>
#include <csignal>

namespace {

constexpr qint64 kMinWavBytes = 44;

QString parseSuperwhisperOutput(const QByteArray &rawBytes) {
    const QString trimmed = QString::fromUtf8(rawBytes).trimmed();
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(trimmed.toUtf8(), &err);
    if (err.error == QJsonParseError::NoError && doc.isObject()) {
        const QJsonObject obj = doc.object();
        for (const char *key : {"text", "finalText", "transcription", "result"}) {
            const QString val = obj.value(QLatin1String(key)).toString().trimmed();
            if (!val.isEmpty())
                return val;
        }
    }
    return trimmed;
}

QString formatProcessError(const QString &program, int exitCode, QProcess::ExitStatus exitStatus,
                           const QByteArray &stdOut, const QByteArray &stdErr) {
    QString detail = QString::fromUtf8(stdErr).trimmed();
    if (detail.isEmpty())
        detail = QString::fromUtf8(stdOut).trimmed();
    if (detail.size() > 400)
        detail = detail.left(400) + QStringLiteral("...");
    if (exitStatus == QProcess::CrashExit)
        return QStringLiteral("%1 crashed%2").arg(program, detail.isEmpty() ? QString() : QStringLiteral(": ") + detail);
    return QStringLiteral("%1 failed (exit %2)%3")
        .arg(program)
        .arg(exitCode)
        .arg(detail.isEmpty() ? QString() : QStringLiteral(": ") + detail);
}

} // namespace

Pipeline::Pipeline(const ToolPaths &tools, QObject *parent)
    : QObject(parent),
      m_tools(tools) {}

Pipeline::~Pipeline() {
    cancel();
}

bool Pipeline::isRecording() const {
    return m_recordProcess && m_recordProcess->state() != QProcess::NotRunning;
}

bool Pipeline::isBusy() const {
    return static_cast<bool>(m_job);
}

void Pipeline::startRecording(const QString &wavPath) {
    if (isRecording() || isBusy()) {
        emit recordingFailed(QStringLiteral("Another dictation operation is already active."));
        return;
    }

    const QFileInfo info(wavPath);
    QDir().mkpath(info.absolutePath());
    QFile::remove(wavPath);

    m_stoppingRecording = false;
    m_recordingWavPath = wavPath;
    m_recordingStartedMs = QDateTime::currentMSecsSinceEpoch();

    auto *proc = new QProcess(this);
    m_recordProcess = proc;
    proc->setProcessChannelMode(QProcess::MergedChannels);

    connect(proc, &QProcess::started, this, [this]() {
        emit recordingStarted();
    });

    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError err) {
        if (proc != m_recordProcess)
            return;
        if (err == QProcess::FailedToStart) {
            m_recordProcess = nullptr;
            proc->deleteLater();
            emit recordingFailed(QStringLiteral("Failed to start %1: %2").arg(m_tools.pwRecord, proc->errorString()));
        }
    });

    connect(proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, proc](int exitCode, QProcess::ExitStatus status) {
                const QByteArray output = proc->readAll();
                if (proc == m_recordProcess)
                    m_recordProcess = nullptr;
                proc->deleteLater();

                const bool wasStopping = m_stoppingRecording;
                m_stoppingRecording = false;
                const QString path = m_recordingWavPath;
                const int duration = static_cast<int>(
                    qMax<qint64>(0, QDateTime::currentMSecsSinceEpoch() - m_recordingStartedMs));

                if (!wasStopping) {
                    const QString detail = QString::fromUtf8(output).trimmed();
                    emit recordingFailed(detail.isEmpty()
                                             ? QStringLiteral("Audio recorder exited unexpectedly (code %1, status %2).")
                                                   .arg(exitCode)
                                                   .arg(static_cast<int>(status))
                                             : detail);
                    return;
                }

                const QFileInfo wavInfo(path);
                if (!wavInfo.exists() || wavInfo.size() <= kMinWavBytes) {
                    emit recordingFailed(QStringLiteral("No audio was recorded."));
                    return;
                }
                emit recordingStopped(path, duration);
            });

    proc->start(m_tools.pwRecord,
                {QStringLiteral("--format"), QStringLiteral("s16"), QStringLiteral("--rate"), QStringLiteral("16000"),
                 QStringLiteral("--channels"), QStringLiteral("1"), wavPath});
}

void Pipeline::stopRecording() {
    if (!m_recordProcess || m_recordProcess->state() == QProcess::NotRunning)
        return;

    m_stoppingRecording = true;
    const qint64 pid = m_recordProcess->processId();
    if (pid > 0) {
        ::kill(static_cast<pid_t>(pid), SIGINT);
    } else {
        m_recordProcess->terminate();
    }

    QPointer<QProcess> guard(m_recordProcess);
    QTimer::singleShot(1500, this, [guard]() {
        if (guard && guard->state() != QProcess::NotRunning)
            guard->kill();
    });
}

void Pipeline::cancel() {
    if (m_recordProcess) {
        m_stoppingRecording = false;
        QProcess *proc = m_recordProcess;
        m_recordProcess = nullptr;
        disconnect(proc, nullptr, this, nullptr);
        if (proc->state() != QProcess::NotRunning) {
            proc->kill();
            proc->waitForFinished(300);
        }
        proc->deleteLater();
    }
    cleanupActiveProcess();
    releaseJob();
}

void Pipeline::runAudioPipeline(const QString &wavPath, const AppConfig &config, const QString &modeOverride,
                                const QString &langOverride, bool doPaste, int durationMs) {
    if (isBusy()) {
        PipelineResult res;
        res.error = QStringLiteral("A dictation job is already running.");
        emit finished(res);
        return;
    }

    const QFileInfo wavInfo(wavPath);
    if (!wavInfo.exists() || wavInfo.size() <= kMinWavBytes) {
        PipelineResult res;
        res.error = QStringLiteral("Audio file is missing or empty: ") + wavPath;
        emit finished(res);
        return;
    }

    m_job = std::make_unique<Job>();
    m_job->config = config;
    m_job->mode = Store::findMode(config, modeOverride.isEmpty() ? config.activeModeId : modeOverride);
    m_job->language = langOverride.isEmpty() ? config.language : langOverride;
    m_job->wavPath = wavInfo.absoluteFilePath();
    m_job->transcriptionBackend = config.transcriptionBackend;
    m_job->postProcessBackend = config.postProcessBackend;
    m_job->durationMs = durationMs;
    m_job->doPaste = doPaste;
    m_job->textOnly = false;
    if (m_holdEventLoop)
        m_locker = std::make_unique<QEventLoopLocker>();

    startStage1();
}

void Pipeline::runTextPipeline(const QString &rawText, const AppConfig &config, const QString &modeOverride,
                               const QString &backendOverride, const QString &langOverride, bool doPaste) {
    if (isBusy()) {
        PipelineResult res;
        res.error = QStringLiteral("A dictation job is already running.");
        emit finished(res);
        return;
    }

    if (rawText.trimmed().isEmpty()) {
        PipelineResult res;
        res.error = QStringLiteral("Input text is empty.");
        emit finished(res);
        return;
    }

    m_job = std::make_unique<Job>();
    m_job->config = config;
    m_job->mode = Store::findMode(config, modeOverride.isEmpty() ? config.activeModeId : modeOverride);
    m_job->language = langOverride.isEmpty() ? config.language : langOverride;
    m_job->rawText = rawText.trimmed();
    m_job->transcriptionBackend = QStringLiteral("text");
    m_job->postProcessBackend = backendOverride.isEmpty() ? config.postProcessBackend : backendOverride;
    if (m_job->postProcessBackend == QLatin1String("none") && backendOverride.isEmpty()) {
        // When explicitly re-running or testing text with post-processor set to none,
        // default to agy unless "none" was passed explicitly.
        m_job->postProcessBackend = QStringLiteral("agy");
    }
    m_job->doPaste = doPaste;
    m_job->textOnly = true;
    if (m_holdEventLoop)
        m_locker = std::make_unique<QEventLoopLocker>();

    if (m_job->postProcessBackend == QLatin1String("none")) {
        finishWithText(m_job->rawText);
        return;
    }

    startStage2();
}

void Pipeline::startStage1() {
    if (!m_job)
        return;

    emit stageChanged(QStringLiteral("transcribing"));

    const QString backend = m_job->transcriptionBackend;
    const bool twoStage = (m_job->postProcessBackend != QLatin1String("none"));

    auto *proc = new QProcess(this);
    m_activeProcess = proc;

    QString program;
    QStringList args;

    if (backend == QLatin1String("agy")) {
        program = m_tools.agy;
        const QString prompt = buildAgyAudioPrompt(m_job->wavPath, m_job->mode, m_job->language,
                                                   m_job->config.vocabularyTerms, m_job->config.replacements,
                                                   twoStage);
        args << QStringLiteral("--output-format") << QStringLiteral("text")
             << QStringLiteral("--disable-slash-commands")
             << QStringLiteral("--dangerously-skip-permissions")
             << QStringLiteral("--print-timeout") << QStringLiteral("90s")
             << QStringLiteral("--add-dir") << QFileInfo(m_job->wavPath).absolutePath();
        if (!m_job->config.agyModel.trimmed().isEmpty())
            args << QStringLiteral("--model") << m_job->config.agyModel.trimmed();
        args << QStringLiteral("--print") << prompt;
    } else if (backend == QLatin1String("superwhisper")) {
        program = m_tools.superwhisper;
        args << QStringLiteral("transcribe") << m_job->wavPath;
    } else if (backend == QLatin1String("custom")) {
        const QString tmpl = m_job->config.customSttCommand.trimmed();
        if (tmpl.isEmpty()) {
            proc->deleteLater();
            m_activeProcess = nullptr;
            failJob(QStringLiteral("Custom STT command is not configured."));
            return;
        }
        QString cmd = tmpl;
        const QString quoted = shellQuote(m_job->wavPath);
        if (cmd.contains(QStringLiteral("{audio}")))
            cmd.replace(QStringLiteral("{audio}"), quoted);
        else
            cmd += QLatin1Char(' ') + quoted;
        program = QStringLiteral("/bin/sh");
        args << QStringLiteral("-c") << cmd;
    } else {
        proc->deleteLater();
        m_activeProcess = nullptr;
        failJob(QStringLiteral("Unsupported transcription backend: ") + backend);
        return;
    }

    connect(proc, &QProcess::errorOccurred, this, [this, proc, program](QProcess::ProcessError err) {
        if (proc != m_activeProcess)
            return;
        if (err == QProcess::FailedToStart) {
            m_activeProcess = nullptr;
            proc->deleteLater();
            failJob(QStringLiteral("Failed to start %1: %2").arg(program, proc->errorString()));
        }
    });

    connect(proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, proc, program, backend, twoStage](int exitCode, QProcess::ExitStatus exitStatus) {
                if (proc != m_activeProcess) {
                    proc->deleteLater();
                    return;
                }
                const QByteArray stdOut = proc->readAllStandardOutput();
                const QByteArray stdErr = proc->readAllStandardError();
                m_activeProcess = nullptr;
                proc->deleteLater();

                if (exitStatus != QProcess::NormalExit || exitCode != 0) {
                    failJob(formatProcessError(program, exitCode, exitStatus, stdOut, stdErr));
                    return;
                }

                QString text;
                if (backend == QLatin1String("superwhisper"))
                    text = parseSuperwhisperOutput(stdOut);
                else
                    text = cleanModelOutput(QString::fromUtf8(stdOut));

                if (text.isEmpty() || text.compare(QStringLiteral("[no speech]"), Qt::CaseInsensitive) == 0) {
                    failJob(QStringLiteral("No speech detected in recording."));
                    return;
                }

                m_job->rawText = text;
                if (twoStage)
                    startStage2();
                else
                    finishWithText(text);
            });

    proc->start(program, args);
    proc->closeWriteChannel();
}

void Pipeline::startStage2() {
    if (!m_job)
        return;

    emit stageChanged(QStringLiteral("processing"));

    const QString backend = m_job->postProcessBackend;
    const QString prompt = buildPostProcessPrompt(m_job->rawText, m_job->mode, m_job->language,
                                                  m_job->config.vocabularyTerms, m_job->config.replacements);

    auto *proc = new QProcess(this);
    m_activeProcess = proc;

    QString program;
    QStringList args;

    if (backend == QLatin1String("agy")) {
        program = m_tools.agy;
        args << QStringLiteral("--output-format") << QStringLiteral("text")
             << QStringLiteral("--disable-slash-commands")
             << QStringLiteral("--dangerously-skip-permissions")
             << QStringLiteral("--print-timeout") << QStringLiteral("90s");
        if (!m_job->config.agyModel.trimmed().isEmpty())
            args << QStringLiteral("--model") << m_job->config.agyModel.trimmed();
        args << QStringLiteral("--print") << prompt;
    } else if (backend == QLatin1String("codex")) {
        m_job->tempDir = std::make_unique<QTemporaryDir>();
        if (!m_job->tempDir->isValid()) {
            proc->deleteLater();
            m_activeProcess = nullptr;
            failJob(QStringLiteral("Failed to create temporary directory for Codex."));
            return;
        }
        m_job->codexOutFile = m_job->tempDir->filePath(QStringLiteral("codex-out.txt"));
        program = m_tools.codex;
        args << QStringLiteral("exec")
             << QStringLiteral("--ephemeral")
             << QStringLiteral("--skip-git-repo-check")
             << QStringLiteral("--sandbox") << QStringLiteral("read-only")
             << QStringLiteral("--color") << QStringLiteral("never")
             << QStringLiteral("-o") << m_job->codexOutFile
             << QStringLiteral("-C") << m_job->tempDir->path();
        if (!m_job->config.codexModel.trimmed().isEmpty())
            args << QStringLiteral("-m") << m_job->config.codexModel.trimmed();
        args << prompt;
    } else {
        proc->deleteLater();
        m_activeProcess = nullptr;
        failJob(QStringLiteral("Unsupported post-process backend: ") + backend);
        return;
    }

    connect(proc, &QProcess::errorOccurred, this, [this, proc, program](QProcess::ProcessError err) {
        if (proc != m_activeProcess)
            return;
        if (err == QProcess::FailedToStart) {
            m_activeProcess = nullptr;
            proc->deleteLater();
            failJob(QStringLiteral("Failed to start %1: %2").arg(program, proc->errorString()));
        }
    });

    connect(proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, proc, program, backend](int exitCode, QProcess::ExitStatus exitStatus) {
                if (proc != m_activeProcess) {
                    proc->deleteLater();
                    return;
                }
                const QByteArray stdOut = proc->readAllStandardOutput();
                const QByteArray stdErr = proc->readAllStandardError();
                m_activeProcess = nullptr;
                proc->deleteLater();

                if (exitStatus != QProcess::NormalExit || exitCode != 0) {
                    failJob(formatProcessError(program, exitCode, exitStatus, stdOut, stdErr));
                    return;
                }

                QString output;
                if (backend == QLatin1String("codex")) {
                    QFile outFile(m_job->codexOutFile);
                    if (outFile.open(QIODevice::ReadOnly))
                        output = cleanModelOutput(QString::fromUtf8(outFile.readAll()));
                    if (output.isEmpty())
                        output = cleanModelOutput(QString::fromUtf8(stdOut));
                } else {
                    output = cleanModelOutput(QString::fromUtf8(stdOut));
                }

                if (output.isEmpty()) {
                    failJob(QStringLiteral("%1 returned empty output.").arg(program));
                    return;
                }

                finishWithText(output);
            });

    proc->start(program, args);
    proc->closeWriteChannel();
}

void Pipeline::finishWithText(const QString &text) {
    if (!m_job)
        return;

    m_job->finalText = Store::applyReplacements(text, m_job->config.replacements).trimmed();
    if (m_job->rawText.isEmpty())
        m_job->rawText = m_job->finalText;

    PipelineResult result;
    result.ok = true;
    result.rawText = m_job->rawText;
    result.finalText = m_job->finalText;
    result.modeId = m_job->mode.id;
    result.modeName = m_job->mode.name;
    result.language = m_job->language;
    result.transcriptionBackend = m_job->transcriptionBackend;
    result.postProcessBackend = m_job->postProcessBackend;
    result.durationMs = m_job->durationMs;

    const bool doPaste = m_job->doPaste;
    const QString textToDeliver = result.finalText;

    if (!doPaste) {
        releaseJob();
        emit finished(result);
        return;
    }

    deliverText(textToDeliver, true, [this, result]() {
        releaseJob();
        emit finished(result);
    });
}

void Pipeline::failJob(const QString &error) {
    PipelineResult result;
    result.ok = false;
    result.error = error;
    if (m_job) {
        result.rawText = m_job->rawText;
        result.modeId = m_job->mode.id;
        result.modeName = m_job->mode.name;
        result.language = m_job->language;
        result.transcriptionBackend = m_job->transcriptionBackend;
        result.postProcessBackend = m_job->postProcessBackend;
        result.durationMs = m_job->durationMs;
    }
    releaseJob();
    emit finished(result);
}

void Pipeline::cleanupActiveProcess() {
    if (!m_activeProcess)
        return;
    QProcess *proc = m_activeProcess;
    m_activeProcess = nullptr;
    disconnect(proc, nullptr, this, nullptr);
    if (proc->state() != QProcess::NotRunning) {
        proc->kill();
        proc->waitForFinished(300);
    }
    proc->deleteLater();
}

void Pipeline::releaseJob() {
    m_job.reset();
    m_locker.reset();
}

void Pipeline::deliverText(const QString &text, bool autoPaste, std::function<void()> onDone) {
    auto *copyProc = new QProcess(this);
    // wl-copy forks a background process that inherits stdout/stderr; redirect
    // them to null so finished() fires as soon as wl-copy forks.
    copyProc->setStandardOutputFile(QProcess::nullDevice());
    copyProc->setStandardErrorFile(QProcess::nullDevice());

    auto doneOnce = std::make_shared<bool>(false);
    auto complete = [doneOnce, onDone]() {
        if (*doneOnce)
            return;
        *doneOnce = true;
        if (onDone)
            onDone();
    };

    const bool hasHyprland = m_tools.forceHyprlandPaste || qEnvironmentVariableIsSet("HYPRLAND_INSTANCE_SIGNATURE");

    auto triggerPaste = [this, autoPaste, hasHyprland, complete]() {
        if (!autoPaste || !hasHyprland) {
            complete();
            return;
        }
        QTimer::singleShot(80, this, [this, complete]() {
            auto *pasteProc = new QProcess(this);
            pasteProc->setStandardOutputFile(QProcess::nullDevice());
            pasteProc->setStandardErrorFile(QProcess::nullDevice());
            connect(pasteProc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
                    [pasteProc, complete](int, QProcess::ExitStatus) {
                        pasteProc->deleteLater();
                        complete();
                    });
            connect(pasteProc, &QProcess::errorOccurred, this, [pasteProc, complete](QProcess::ProcessError) {
                pasteProc->deleteLater();
                complete();
            });
            pasteProc->start(m_tools.hyprctl, {QStringLiteral("dispatch"), QStringLiteral("o.universal_paste")});
        });
    };

    connect(copyProc, &QProcess::started, this, [copyProc, text]() {
        copyProc->write(text.toUtf8());
        copyProc->closeWriteChannel();
    });
    connect(copyProc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [copyProc, triggerPaste](int, QProcess::ExitStatus) {
                copyProc->deleteLater();
                triggerPaste();
            });
    connect(copyProc, &QProcess::errorOccurred, this, [copyProc, complete](QProcess::ProcessError) {
        copyProc->deleteLater();
        complete();
    });

    copyProc->start(m_tools.wlCopy, {});
}

void Pipeline::sendNotification(const QString &title, const QString &body, bool transient) const {
    QStringList args;
    args << QStringLiteral("-a") << QStringLiteral("Vox")
         << QStringLiteral("-r") << QStringLiteral("94821");
    if (transient)
        args << QStringLiteral("-t") << QStringLiteral("3000");
    args << title << body;
    QProcess::startDetached(m_tools.notifySend, args);
}

RecordingState Pipeline::readRecordingState(const QString &statePath) {
    RecordingState state;
    QFile file(statePath);
    if (!file.open(QIODevice::ReadOnly))
        return state;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject())
        return state;
    const QJsonObject obj = doc.object();
    state.pid = obj.value(QStringLiteral("pid")).toInteger();
    state.wavPath = obj.value(QStringLiteral("wavPath")).toString();
    state.startedAtMs = obj.value(QStringLiteral("startedAtMs")).toInteger();
    return state;
}

bool Pipeline::writeRecordingState(const QString &statePath, const RecordingState &state, QString *error) {
    const QFileInfo info(statePath);
    QDir().mkpath(info.absolutePath());
    QJsonObject obj;
    obj.insert(QStringLiteral("pid"), state.pid);
    obj.insert(QStringLiteral("wavPath"), state.wavPath);
    obj.insert(QStringLiteral("startedAtMs"), state.startedAtMs);

    QSaveFile file(statePath);
    file.setDirectWriteFallback(false);
    if (!file.open(QIODevice::WriteOnly)) {
        if (error)
            *error = file.errorString();
        return false;
    }
    const QByteArray data = QJsonDocument(obj).toJson(QJsonDocument::Compact);
    if (file.write(data) != data.size() || !file.commit()) {
        if (error)
            *error = file.errorString();
        return false;
    }
    return true;
}

void Pipeline::clearRecordingState(const QString &statePath) {
    QFile::remove(statePath);
}

bool Pipeline::isProcessAlive(qint64 pid) {
    if (pid <= 0)
        return false;
    if (::kill(static_cast<pid_t>(pid), 0) == 0)
        return true;
    return errno == EPERM;
}

bool Pipeline::startDetachedRecording(const QString &statePath, const QString &wavPath, const QString &pwRecordBin,
                                      QString *error) {
    QDir().mkpath(QFileInfo(wavPath).absolutePath());
    QFile::remove(wavPath);

    qint64 pid = 0;
    const bool ok = QProcess::startDetached(
        pwRecordBin,
        {QStringLiteral("--format"), QStringLiteral("s16"), QStringLiteral("--rate"), QStringLiteral("16000"),
         QStringLiteral("--channels"), QStringLiteral("1"), wavPath},
        QString(), &pid);
    if (!ok || pid <= 0) {
        if (error)
            *error = QStringLiteral("Failed to launch ") + pwRecordBin;
        return false;
    }

    RecordingState state;
    state.pid = pid;
    state.wavPath = wavPath;
    state.startedAtMs = QDateTime::currentMSecsSinceEpoch();
    return writeRecordingState(statePath, state, error);
}

bool Pipeline::stopDetachedRecorder(qint64 pid, QString *error) {
    if (!isProcessAlive(pid)) {
        if (error)
            *error = QStringLiteral("Recorder process is not running.");
        return false;
    }

    if (::kill(static_cast<pid_t>(pid), SIGINT) != 0) {
        if (error)
            *error = QStringLiteral("Failed to signal recorder process.");
        return false;
    }

    for (int i = 0; i < 60; ++i) {
        if (!isProcessAlive(pid))
            return true;
        QThread::msleep(20);
    }

    ::kill(static_cast<pid_t>(pid), SIGTERM);
    for (int i = 0; i < 15; ++i) {
        if (!isProcessAlive(pid))
            return true;
        QThread::msleep(20);
    }

    ::kill(static_cast<pid_t>(pid), SIGKILL);
    return true;
}

QString Pipeline::buildLanguageDirective(const QString &language) {
    if (language == QLatin1String("en"))
        return QStringLiteral("The speech/input is in English. Output in English.");
    if (language == QLatin1String("sv")) {
        return QStringLiteral("The speech/input is in Swedish. Output in Swedish with accurate Swedish orthography "
                              "(including å, ä, ö).");
    }
    return QStringLiteral("The speaker may speak English, Swedish, or switch between both (Swenglish). Preserve "
                          "accurate Swedish characters (å, ä, ö) when speaking Swedish, and keep the output in the "
                          "spoken language unless the mode explicitly asks to translate.");
}

QString Pipeline::buildVocabularySection(const QStringList &terms, const QList<ReplacementRule> &replacements) {
    QStringList parts;
    if (!terms.isEmpty())
        parts << QStringLiteral("Recognize and spell these domain terms accurately: %1.").arg(terms.join(QStringLiteral(", ")));
    if (!replacements.isEmpty()) {
        QStringList pairs;
        for (const ReplacementRule &rule : replacements) {
            if (!rule.from.isEmpty() && !rule.to.isEmpty())
                pairs << QStringLiteral("%1 -> %2").arg(rule.from, rule.to);
        }
        if (!pairs.isEmpty())
            parts << QStringLiteral("Preferred spellings/replacements: %1.").arg(pairs.join(QStringLiteral("; ")));
    }
    return parts.join(QStringLiteral("\n"));
}

QString Pipeline::buildAgyAudioPrompt(const QString &wavPath, const Mode &mode, const QString &language,
                                      const QStringList &terms, const QList<ReplacementRule> &replacements,
                                      bool verbatimOnly) {
    QStringList lines;
    lines << QStringLiteral("Use the read_file tool to inspect the audio recording at: %1").arg(wavPath);
    if (verbatimOnly) {
        lines << QStringLiteral("Transcribe the spoken audio faithfully word-for-word.");
    } else {
        lines << QStringLiteral("Transcribe the spoken audio and apply the \"%1\" mode instructions below.")
                     .arg(mode.name);
        lines << QStringLiteral("Mode instructions: ") + mode.prompt;
    }
    lines << buildLanguageDirective(language);
    const QString vocab = buildVocabularySection(terms, replacements);
    if (!vocab.isEmpty())
        lines << vocab;
    lines << QStringLiteral("If the audio contains only silence or no intelligible speech, output exactly: "
                            "[no speech]");
    lines << QStringLiteral("Output ONLY the final text. Do not include commentary, labels, markdown code fences, "
                            "or surrounding quotation marks.");
    return lines.join(QStringLiteral("\n\n"));
}

QString Pipeline::buildPostProcessPrompt(const QString &rawText, const Mode &mode, const QString &language,
                                         const QStringList &terms, const QList<ReplacementRule> &replacements) {
    QStringList lines;
    lines << QStringLiteral("You are a dictation post-processor. Transform the transcript inside <transcript> tags "
                            "according to the \"%1\" mode.")
                 .arg(mode.name);
    lines << QStringLiteral("Mode instructions: ") + mode.prompt;
    lines << buildLanguageDirective(language);
    const QString vocab = buildVocabularySection(terms, replacements);
    if (!vocab.isEmpty())
        lines << vocab;
    lines << QStringLiteral("Output ONLY the resulting text with no preamble, explanation, markdown code fences, or "
                            "surrounding quotes.");
    lines << QStringLiteral("<transcript>\n%1\n</transcript>").arg(rawText);
    return lines.join(QStringLiteral("\n\n"));
}

QString Pipeline::cleanModelOutput(const QString &raw) {
    QString s = raw.trimmed();
    if (s.startsWith(QStringLiteral("```")) && s.endsWith(QStringLiteral("```"))) {
        const qsizetype firstNewline = s.indexOf(QLatin1Char('\n'));
        if (firstNewline > 0 && s.size() > firstNewline + 4) {
            s = s.mid(firstNewline + 1, s.size() - firstNewline - 4).trimmed();
        }
    }
    if (s.size() >= 2 && s.startsWith(QLatin1Char('"')) && s.endsWith(QLatin1Char('"')))
        s = s.mid(1, s.size() - 2).trimmed();
    return s;
}

QString Pipeline::shellQuote(const QString &arg) {
    QString quoted = arg;
    quoted.replace(QStringLiteral("'"), QStringLiteral("'\\''"));
    return QLatin1Char('\'') + quoted + QLatin1Char('\'');
}
