#include "pipeline.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHttpMultiPart>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkRequest>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QStandardPaths>
#include <QUrl>
#include <QThread>
#include <QTimer>
#include <QUuid>
#include <QtEndian>

#include <cerrno>
#include <cmath>
#include <csignal>
#include <cstring>

#ifdef Q_OS_WIN
#include "glowmeter.h"
#include <QAudioDevice>
#include <QAudioFormat>
#include <QMediaDevices>
#include <io.h>
#include <windows.h>
#endif

namespace {

constexpr qint64 kMinWavBytes = 44;
constexpr qint64 kCompressMinWavBytes = 4096;
constexpr int kStopTailGraceMs = 200;
constexpr int kWorkerReplyTimeoutMs = 95000;
constexpr int kFfmpegTimeoutMs = 15000;
constexpr int kSubprocessTimeoutMs = 95000;
constexpr int kDeliveryTimeoutMs = 3000;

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

QString resolveGeminiApiKey(const AppConfig &config) {
    QString key = config.geminiApiKey.trimmed();
    if (!key.isEmpty())
        return key;
    key = qEnvironmentVariable("GEMINI_API_KEY").trimmed();
    if (!key.isEmpty())
        return key;
    return qEnvironmentVariable("GOOGLE_API_KEY").trimmed();
}

QString resolveGeminiBaseUrl(const ToolPaths &tools) {
    QString base = tools.geminiBaseUrl.trimmed();
    if (base.isEmpty())
        base = QStringLiteral("https://generativelanguage.googleapis.com/v1beta");
    while (base.endsWith(QLatin1Char('/')))
        base.chop(1);
    return base;
}

QString extractGeminiResponseText(const QJsonObject &obj) {
    const QJsonArray candidates = obj.value(QStringLiteral("candidates")).toArray();
    if (candidates.isEmpty())
        return {};
    const QJsonArray parts = candidates.first().toObject()
                                 .value(QStringLiteral("content")).toObject()
                                 .value(QStringLiteral("parts")).toArray();
    QStringList chunks;
    for (const QJsonValue &val : parts) {
        const QJsonObject part = val.toObject();
        if (part.value(QStringLiteral("thought")).toBool(false))
            continue;
        const QString text = part.value(QStringLiteral("text")).toString();
        if (!text.isEmpty())
            chunks << text;
    }
    return chunks.join(QString());
}

#ifdef Q_OS_WIN
QByteArray makeWavHeader(quint32 sampleRate, quint16 channels, quint16 bitsPerSample, quint32 dataBytes) {
    QByteArray hdr(44, '\0');
    auto *p = reinterpret_cast<uchar *>(hdr.data());
    std::memcpy(p, "RIFF", 4);
    qToLittleEndian<quint32>(36u + dataBytes, p + 4);
    std::memcpy(p + 8, "WAVEfmt ", 8);
    qToLittleEndian<quint32>(16u, p + 16);
    qToLittleEndian<quint16>(1u, p + 20);
    qToLittleEndian<quint16>(channels, p + 22);
    qToLittleEndian<quint32>(sampleRate, p + 24);
    const quint32 byteRate = sampleRate * channels * (bitsPerSample / 8u);
    const quint16 blockAlign = static_cast<quint16>(channels * (bitsPerSample / 8u));
    qToLittleEndian<quint32>(byteRate, p + 28);
    qToLittleEndian<quint16>(blockAlign, p + 32);
    qToLittleEndian<quint16>(bitsPerSample, p + 34);
    std::memcpy(p + 36, "data", 4);
    qToLittleEndian<quint32>(dataBytes, p + 40);
    return hdr;
}

bool setWinClipboardText(const QString &text) {
    const std::wstring wide = text.toStdWString();
    const SIZE_T bytes = (wide.size() + 1) * sizeof(wchar_t);
    bool opened = false;
    for (int attempt = 0; attempt < 5; ++attempt) {
        if (OpenClipboard(nullptr)) {
            opened = true;
            break;
        }
        Sleep(10);
    }
    if (!opened)
        return false;

    EmptyClipboard();
    HGLOBAL hMem = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (!hMem) {
        CloseClipboard();
        return false;
    }
    void *dst = GlobalLock(hMem);
    if (!dst) {
        GlobalFree(hMem);
        CloseClipboard();
        return false;
    }
    std::memcpy(dst, wide.c_str(), bytes);
    GlobalUnlock(hMem);
    if (!SetClipboardData(CF_UNICODETEXT, hMem)) {
        GlobalFree(hMem);
        CloseClipboard();
        return false;
    }
    CloseClipboard();
    return true;
}

void sendWinPasteShortcut() {
    HWND fg = GetForegroundWindow();
    QString className;
    QString exeName;
    if (fg) {
        wchar_t cls[256]{};
        if (GetClassNameW(fg, cls, 256) > 0)
            className = QString::fromWCharArray(cls);
        DWORD pid = 0;
        GetWindowThreadProcessId(fg, &pid);
        if (pid != 0) {
            HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
            if (hProc) {
                wchar_t path[MAX_PATH]{};
                DWORD len = MAX_PATH;
                if (QueryFullProcessImageNameW(hProc, 0, path, &len))
                    exeName = QFileInfo(QString::fromWCharArray(path, static_cast<int>(len))).fileName();
                CloseHandle(hProc);
            }
        }
    }

    const bool useCtrlShiftV = Pipeline::isTerminalWindowClass(className, exeName);
    QList<INPUT> inputs;
    auto pushKey = [&inputs](WORD vk, bool up, bool extended = false) {
        INPUT in{};
        in.type = INPUT_KEYBOARD;
        in.ki.wVk = vk;
        in.ki.wScan = static_cast<WORD>(MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
        in.ki.dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (extended ? KEYEVENTF_EXTENDEDKEY : 0);
        inputs.append(in);
    };

    const struct {
        WORD vk;
        bool ext;
    } modifiers[] = {
        {VK_LSHIFT, false}, {VK_RSHIFT, false}, {VK_LCONTROL, false}, {VK_RCONTROL, true},
        {VK_LMENU, false},  {VK_RMENU, true},   {VK_LWIN, true},      {VK_RWIN, true},
    };
    for (const auto &mod : modifiers) {
        if (GetAsyncKeyState(mod.vk) & 0x8000)
            pushKey(mod.vk, true, mod.ext);
    }

    pushKey(VK_LCONTROL, false);
    if (useCtrlShiftV)
        pushKey(VK_LSHIFT, false);
    pushKey('V', false);
    pushKey('V', true);
    if (useCtrlShiftV)
        pushKey(VK_LSHIFT, true);
    pushKey(VK_LCONTROL, true);

    SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
}

QString queryProcessCommandLineWin(HANDLE hProc) {
    using NtQueryInformationProcessFn = LONG(NTAPI *)(HANDLE, ULONG, PVOID, ULONG, PULONG);
    static auto ntQuery = reinterpret_cast<NtQueryInformationProcessFn>(
        GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtQueryInformationProcess"));
    if (!ntQuery)
        return {};
    struct UnicodeString {
        USHORT Length;
        USHORT MaximumLength;
        PWSTR Buffer;
    };
    QByteArray buf(4096, '\0');
    ULONG needed = 0;
    LONG status = ntQuery(hProc, 60 /* ProcessCommandLineInformation */, buf.data(),
                          static_cast<ULONG>(buf.size()), &needed);
    if (status == static_cast<LONG>(0xC0000004L) && needed > static_cast<ULONG>(buf.size()) && needed <= 65536) {
        buf.resize(static_cast<qsizetype>(needed));
        status = ntQuery(hProc, 60, buf.data(), needed, &needed);
    }
    if (status < 0)
        return {};
    const auto *us = reinterpret_cast<const UnicodeString *>(buf.constData());
    if (!us->Buffer || us->Length == 0)
        return {};
    return QString::fromWCharArray(us->Buffer, us->Length / sizeof(wchar_t));
}
#endif

} // namespace

Pipeline::Pipeline(const ToolPaths &tools, QObject *parent)
    : QObject(parent),
      m_tools(tools) {}

Pipeline::~Pipeline() {
    cancel();
}

bool Pipeline::isRecording() const {
#ifdef Q_OS_WIN
    if (m_audioSource)
        return true;
#endif
    return m_recordProcess && m_recordProcess->state() != QProcess::NotRunning;
}

bool Pipeline::isBusy() const {
    return static_cast<bool>(m_job);
}

void Pipeline::startRecording(const QString &wavPath, const QString &glowSocket) {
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

#ifdef Q_OS_WIN
    const QAudioDevice device = QMediaDevices::defaultAudioInput();
    if (device.isNull()) {
        emit recordingFailed(QStringLiteral("No audio input device found."));
        return;
    }

    QAudioFormat format;
    format.setSampleRate(16000);
    format.setChannelCount(1);
    format.setSampleFormat(QAudioFormat::Int16);

    auto *file = new QFile(wavPath, this);
    if (!file->open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        const QString err = file->errorString();
        delete file;
        emit recordingFailed(QStringLiteral("Failed to open WAV file for recording: ") + err);
        return;
    }
    const QByteArray hdr = makeWavHeader(16000, 1, 16, 0);
    if (file->write(hdr) != hdr.size()) {
        const QString err = file->errorString();
        file->close();
        QFile::remove(wavPath);
        delete file;
        emit recordingFailed(QStringLiteral("Failed to write WAV header: ") + err);
        return;
    }
    file->flush();
    m_wavFile = file;
    m_wavDataBytes = 0;

    auto *audio = new QAudioSource(device, format, this);
    m_audioSource = audio;
    connect(audio, &QAudioSource::stateChanged, this, [this, audio](QAudio::State state) {
        if (audio != m_audioSource)
            return;
        if (state == QAudio::StoppedState && !m_stoppingRecording && audio->error() != QAudio::NoError) {
            const int errCode = static_cast<int>(audio->error());
            m_audioSource = nullptr;
            m_audioIo = nullptr;
            audio->deleteLater();
            if (m_wavFile) {
                m_wavFile->close();
                QFile::remove(m_recordingWavPath);
                m_wavFile->deleteLater();
                m_wavFile = nullptr;
            }
            emit recordingFailed(QStringLiteral("Audio capture stopped unexpectedly (error %1).").arg(errCode));
        }
    });

    m_audioIo = audio->start();
    if (!m_audioIo || audio->error() != QAudio::NoError) {
        const int errCode = static_cast<int>(audio->error());
        m_audioSource = nullptr;
        m_audioIo = nullptr;
        audio->deleteLater();
        m_wavFile->close();
        QFile::remove(wavPath);
        m_wavFile->deleteLater();
        m_wavFile = nullptr;
        emit recordingFailed(QStringLiteral("Failed to start audio capture (error %1).").arg(errCode));
        return;
    }

    auto pendingFlush = std::make_shared<qint64>(0);
    auto meter = glowSocket.isEmpty() ? nullptr : std::make_shared<GlowMeter>(glowSocket);
    connect(m_audioIo, &QIODevice::readyRead, this, [this, pendingFlush, meter]() {
        if (!m_audioIo || !m_wavFile)
            return;
        const QByteArray chunk = m_audioIo->readAll();
        if (chunk.isEmpty())
            return;
        if (meter)
            meter->feed(chunk);
        const qint64 written = m_wavFile->write(chunk);
        if (written > 0) {
            m_wavDataBytes += written;
            *pendingFlush += written;
            if (*pendingFlush >= 4096) {
                *pendingFlush = 0;
                m_wavFile->flush();
                const int fd = m_wavFile->handle();
                if (fd >= 0)
                    FlushFileBuffers(reinterpret_cast<HANDLE>(_get_osfhandle(fd)));
            }
        }
    });

    emit recordingStarted();
    return;
#else
    Q_UNUSED(glowSocket)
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
                {QStringLiteral("--latency"), QStringLiteral("20ms"), QStringLiteral("--format"), QStringLiteral("s16"),
                 QStringLiteral("--rate"), QStringLiteral("16000"), QStringLiteral("--channels"), QStringLiteral("1"),
                 wavPath});
#endif
}

void Pipeline::stopRecording() {
#ifdef Q_OS_WIN
    if (!m_audioSource || m_stoppingRecording)
        return;
    m_stoppingRecording = true;
    QPointer<QAudioSource> guard(m_audioSource);
    QTimer::singleShot(kStopTailGraceMs, this, [this, guard]() {
        if (!guard || guard != m_audioSource)
            return;
        if (m_audioIo && m_wavFile) {
            const QByteArray tail = m_audioIo->readAll();
            if (!tail.isEmpty()) {
                const qint64 written = m_wavFile->write(tail);
                if (written > 0)
                    m_wavDataBytes += written;
            }
        }
        guard->stop();
        m_audioSource = nullptr;
        m_audioIo = nullptr;
        guard->deleteLater();

        const QString path = m_recordingWavPath;
        const int duration = static_cast<int>(
            qMax<qint64>(0, QDateTime::currentMSecsSinceEpoch() - m_recordingStartedMs));
        m_stoppingRecording = false;
        finishWindowsRecording(path, duration);
    });
    return;
#else
    if (!m_recordProcess || m_recordProcess->state() == QProcess::NotRunning || m_stoppingRecording)
        return;

    m_stoppingRecording = true;
    QPointer<QProcess> guard(m_recordProcess);
    // Let the last spoken syllables flush through PipeWire before interrupting.
    QTimer::singleShot(kStopTailGraceMs, this, [this, guard]() {
        if (!guard || guard->state() == QProcess::NotRunning)
            return;
        const qint64 pid = guard->processId();
        if (pid > 0) {
            ::kill(static_cast<pid_t>(pid), SIGINT);
        } else {
            guard->terminate();
        }
        QTimer::singleShot(1500, this, [guard]() {
            if (guard && guard->state() != QProcess::NotRunning)
                guard->kill();
        });
    });
#endif
}

#ifdef Q_OS_WIN
void Pipeline::finishWindowsRecording(const QString &wavPath, int durationMs) {
    if (m_wavFile) {
        const quint32 dataBytes = static_cast<quint32>(qMax<qint64>(0, m_wavDataBytes));
        const QByteArray hdr = makeWavHeader(16000, 1, 16, dataBytes);
        m_wavFile->seek(0);
        m_wavFile->write(hdr);
        m_wavFile->flush();
        m_wavFile->close();
        m_wavFile->deleteLater();
        m_wavFile = nullptr;
    }
    m_wavDataBytes = 0;

    const QFileInfo wavInfo(wavPath);
    if (!wavInfo.exists() || wavInfo.size() <= kMinWavBytes) {
        emit recordingFailed(QStringLiteral("No audio was recorded."));
        return;
    }
    emit recordingStopped(wavPath, durationMs);
}
#endif

void Pipeline::cancel() {
    ++m_jobGeneration;
#ifdef Q_OS_WIN
    if (m_audioSource) {
        m_stoppingRecording = false;
        QAudioSource *audio = m_audioSource;
        m_audioSource = nullptr;
        m_audioIo = nullptr;
        disconnect(audio, nullptr, this, nullptr);
        audio->stop();
        audio->deleteLater();
    }
    if (m_wavFile) {
        m_wavFile->close();
        QFile::remove(m_recordingWavPath);
        m_wavFile->deleteLater();
        m_wavFile = nullptr;
    }
    m_wavDataBytes = 0;
#endif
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
    cleanupDelivery();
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

    const double peakRms = wavPeakWindowRms(wavInfo.absoluteFilePath(), 100);
    if (peakRms >= 0.0 && peakRms < 85.0) {
        PipelineResult res;
        res.durationMs = durationMs;
        res.transcriptionBackend = config.transcriptionBackend;
        res.postProcessBackend = config.postProcessBackend;
        res.error = QStringLiteral("No speech detected in recording.");
        emit finished(res);
        return;
    }

    ++m_jobGeneration;
    m_job = std::make_unique<Job>();
    m_job->config = config;
    m_job->mode = Store::findMode(config, modeOverride.isEmpty() ? config.activeModeId : modeOverride);
    m_job->language = langOverride.isEmpty() ? config.language : langOverride;
    m_job->wavPath = wavInfo.absoluteFilePath();
    m_job->transcriptionBackend = config.transcriptionBackend;
    m_job->postProcessBackend = config.postProcessBackend;
    m_job->durationMs = durationMs;
    m_job->doPaste = doPaste;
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

    ++m_jobGeneration;
    m_job = std::make_unique<Job>();
    m_job->config = config;
    m_job->mode = Store::findMode(config, modeOverride.isEmpty() ? config.activeModeId : modeOverride);
    m_job->language = langOverride.isEmpty() ? config.language : langOverride;
    m_job->rawText = rawText.trimmed();
    m_job->transcriptionBackend = QStringLiteral("text");
    m_job->postProcessBackend = backendOverride.isEmpty() ? config.postProcessBackend : backendOverride;
    if (m_job->postProcessBackend == QLatin1String("none") && backendOverride.isEmpty())
        m_job->postProcessBackend = QStringLiteral("agy");
    m_job->doPaste = doPaste;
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

    if (backend == QLatin1String("openai")) {
        QString apiKey = m_job->config.openaiApiKey.trimmed();
        if (apiKey.isEmpty())
            apiKey = qEnvironmentVariable("OPENAI_API_KEY").trimmed();
        if (apiKey.isEmpty()) {
            failJob(QStringLiteral("OpenAI API key is not configured. Add it in Settings or set OPENAI_API_KEY."));
            return;
        }

        const QFileInfo wavInfo(m_job->wavPath);
        const bool shouldCompress = wavInfo.fileName().endsWith(QStringLiteral(".wav"), Qt::CaseInsensitive)
                                    && wavInfo.size() > kCompressMinWavBytes
                                    && !m_tools.ffmpeg.isEmpty();
        if (shouldCompress) {
            const QString outDir = !m_tools.workerRuntimeDir.isEmpty()
                                       ? m_tools.workerRuntimeDir
                                       : ((!m_tools.workerSocketPath.isEmpty()
                                           && (m_tools.workerSocketPath.contains('/')
                                               || m_tools.workerSocketPath.contains('\\')))
                                              ? QFileInfo(m_tools.workerSocketPath).absolutePath()
                                              : wavInfo.absolutePath());
            QDir().mkpath(outDir);
            const QString mp3Path = outDir + QStringLiteral("/vox-oai-")
                                    + QUuid::createUuid().toString(QUuid::Id128).left(8) + QStringLiteral(".mp3");
            m_job->compressedAudioPath = mp3Path;

            auto *ff = new QProcess(this);
            m_activeProcess = ff;
            connect(ff, &QProcess::errorOccurred, this, [this, ff, apiKey, twoStage](QProcess::ProcessError) {
                if (ff != m_activeProcess)
                    return;
                m_activeProcess = nullptr;
                ff->deleteLater();
                if (m_job)
                    runStage1OpenAi(m_job->wavPath, apiKey, twoStage);
            });
            connect(ff, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
                    [this, ff, mp3Path, apiKey, twoStage](int exitCode, QProcess::ExitStatus exitStatus) {
                        if (ff != m_activeProcess) {
                            ff->deleteLater();
                            return;
                        }
                        m_activeProcess = nullptr;
                        ff->deleteLater();
                        if (!m_job)
                            return;
                        const QFileInfo mp3Info(mp3Path);
                        if (exitStatus == QProcess::NormalExit && exitCode == 0 && mp3Info.exists()
                            && mp3Info.size() > 0) {
                            runStage1OpenAi(mp3Path, apiKey, twoStage);
                        } else {
                            QFile::remove(mp3Path);
                            m_job->compressedAudioPath.clear();
                            runStage1OpenAi(m_job->wavPath, apiKey, twoStage);
                        }
                    });
            QString ffProg = m_tools.ffmpeg;
            QStringList ffArgs{QStringLiteral("-y"), QStringLiteral("-loglevel"), QStringLiteral("error"),
                               QStringLiteral("-i"), m_job->wavPath, QStringLiteral("-c:a"), QStringLiteral("libmp3lame"),
                               QStringLiteral("-b:a"), QStringLiteral("32k"), QStringLiteral("-ac"), QStringLiteral("1"),
                               QStringLiteral("-ar"), QStringLiteral("16000"), mp3Path};
            configureSubprocess(ff, ffProg, ffArgs);
            ff->start(ffProg, ffArgs);
            attachProcessTimeout(ff, kFfmpegTimeoutMs, [this, mp3Path, apiKey, twoStage]() {
                QFile::remove(mp3Path);
                if (m_job) {
                    m_job->compressedAudioPath.clear();
                    runStage1OpenAi(m_job->wavPath, apiKey, twoStage);
                }
            });
            return;
        }
        runStage1OpenAi(m_job->wavPath, apiKey, twoStage);
        return;
    }

    if (backend == QLatin1String("agy") || backend == QLatin1String("gemini")) {
        QString geminiKey;
        if (backend == QLatin1String("gemini")) {
            geminiKey = resolveGeminiApiKey(m_job->config);
            if (geminiKey.isEmpty()) {
                failJob(QStringLiteral("Gemini API key is not configured. Add it in Settings or set GEMINI_API_KEY."));
                return;
            }
        }

        auto launchStage1 = [this, backend, geminiKey, twoStage](const QString &audioPath) {
            if (backend == QLatin1String("gemini"))
                runStage1Gemini(audioPath, geminiKey, twoStage);
            else
                runStage1Agy(audioPath, twoStage);
        };

        const QFileInfo wavInfo(m_job->wavPath);
        const bool shouldCompress = wavInfo.fileName().endsWith(QStringLiteral(".wav"), Qt::CaseInsensitive)
                                    && wavInfo.size() > kCompressMinWavBytes
                                    && !m_tools.ffmpeg.isEmpty();
        if (shouldCompress) {
            const QString outDir = !m_tools.workerRuntimeDir.isEmpty()
                                       ? m_tools.workerRuntimeDir
                                       : ((!m_tools.workerSocketPath.isEmpty()
                                           && (m_tools.workerSocketPath.contains('/')
                                               || m_tools.workerSocketPath.contains('\\')))
                                              ? QFileInfo(m_tools.workerSocketPath).absolutePath()
                                              : wavInfo.absolutePath());
            QDir().mkpath(outDir);
            const QString oggPath = outDir + QStringLiteral("/vox-comp-")
                                    + QUuid::createUuid().toString(QUuid::Id128).left(8) + QStringLiteral(".ogg");
            m_job->compressedAudioPath = oggPath;

            auto *ff = new QProcess(this);
            m_activeProcess = ff;
            connect(ff, &QProcess::errorOccurred, this, [this, ff, launchStage1](QProcess::ProcessError) {
                if (ff != m_activeProcess)
                    return;
                m_activeProcess = nullptr;
                ff->deleteLater();
                if (m_job)
                    launchStage1(m_job->wavPath);
            });
            connect(ff, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
                    [this, ff, oggPath, launchStage1](int exitCode, QProcess::ExitStatus exitStatus) {
                        if (ff != m_activeProcess) {
                            ff->deleteLater();
                            return;
                        }
                        m_activeProcess = nullptr;
                        ff->deleteLater();
                        if (!m_job)
                            return;
                        const QFileInfo oggInfo(oggPath);
                        if (exitStatus == QProcess::NormalExit && exitCode == 0 && oggInfo.exists()
                            && oggInfo.size() > 0) {
                            launchStage1(oggPath);
                        } else {
                            QFile::remove(oggPath);
                            m_job->compressedAudioPath.clear();
                            launchStage1(m_job->wavPath);
                        }
                    });
            QString ffProg = m_tools.ffmpeg;
            QStringList ffArgs{QStringLiteral("-y"), QStringLiteral("-loglevel"), QStringLiteral("error"),
                               QStringLiteral("-i"), m_job->wavPath, QStringLiteral("-c:a"), QStringLiteral("libopus"),
                               QStringLiteral("-b:a"), QStringLiteral("24k"), QStringLiteral("-application"),
                               QStringLiteral("voip"), oggPath};
            configureSubprocess(ff, ffProg, ffArgs);
            ff->start(ffProg, ffArgs);
            attachProcessTimeout(ff, kFfmpegTimeoutMs, [this, oggPath, launchStage1]() {
                QFile::remove(oggPath);
                if (m_job) {
                    m_job->compressedAudioPath.clear();
                    launchStage1(m_job->wavPath);
                }
            });
            return;
        }
        launchStage1(m_job->wavPath);
        return;
    }

    auto *proc = new QProcess(this);
    m_activeProcess = proc;

    QString program;
    QStringList args;

    if (backend == QLatin1String("superwhisper")) {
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
#ifdef Q_OS_WIN
        QString winQuoted = QDir::toNativeSeparators(m_job->wavPath);
        winQuoted.replace(QLatin1Char('"'), QStringLiteral("\\\""));
        winQuoted = QLatin1Char('"') + winQuoted + QLatin1Char('"');
        if (cmd.contains(QStringLiteral("{audio}")))
            cmd.replace(QStringLiteral("{audio}"), winQuoted);
        else
            cmd += QLatin1Char(' ') + winQuoted;
        program = QStringLiteral("cmd.exe");
        args << QStringLiteral("/d") << QStringLiteral("/c") << cmd;
#else
        const QString quoted = shellQuote(m_job->wavPath);
        if (cmd.contains(QStringLiteral("{audio}")))
            cmd.replace(QStringLiteral("{audio}"), quoted);
        else
            cmd += QLatin1Char(' ') + quoted;
        program = QStringLiteral("/bin/sh");
        args << QStringLiteral("-c") << cmd;
#endif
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

                const QString text = (backend == QLatin1String("superwhisper"))
                                         ? parseSuperwhisperOutput(stdOut)
                                         : cleanModelOutput(QString::fromUtf8(stdOut));
                if (text.isEmpty()) {
                    failJob(QStringLiteral("%1 returned empty output.").arg(program));
                    return;
                }

                m_job->rawText = text;
                if (twoStage)
                    startStage2();
                else
                    finishWithText(text);
            });

    configureSubprocess(proc, program, args);
    proc->start(program, args);
    proc->closeWriteChannel();
    attachProcessTimeout(proc, kSubprocessTimeoutMs, [this, program]() {
        failJob(QStringLiteral("%1 timed out.").arg(program));
    });
}

void Pipeline::runStage1Agy(const QString &audioPath, bool twoStage) {
    if (!m_job)
        return;

    const QString prompt = buildAgyAudioPrompt(audioPath, m_job->mode, m_job->language, m_job->config.vocabularyTerms,
                                               m_job->config.replacements, twoStage);
    runAgyViaWorkerOrDirect(prompt, audioPath, [this, twoStage](bool ok, const QString &raw, const QString &err,
                                                                const TokenUsage &usage) {
        if (!m_job)
            return;
        if (!ok) {
            failJob(err);
            return;
        }
        const QString text = cleanModelOutput(raw);
        if (text.isEmpty() || text.compare(QStringLiteral("[no speech]"), Qt::CaseInsensitive) == 0) {
            failJob(QStringLiteral("No speech detected in recording."));
            return;
        }
        TokenUsage recorded = usage;
        recorded.backend = QStringLiteral("agy");
        if (recorded.model.isEmpty()) {
            const QString cfgModel = m_job->config.agyModel.trimmed();
            recorded.model = cfgModel.isEmpty() ? QStringLiteral("agy-default") : cfgModel;
        }
        recorded.audioSeconds = m_job->durationMs > 0 ? (m_job->durationMs / 1000.0) : 0.0;
        m_job->usages.append(recorded);

        m_job->rawText = text;
        if (twoStage)
            startStage2();
        else
            finishWithText(text);
    });
}

void Pipeline::runStage1OpenAi(const QString &audioPath, const QString &apiKey, bool twoStage) {
    if (!m_job)
        return;

    QFile audioFile(audioPath);
    if (!audioFile.open(QIODevice::ReadOnly)) {
        failJob(QStringLiteral("Failed to read audio file: ") + audioFile.errorString());
        return;
    }
    const QByteArray audioBytes = audioFile.readAll();
    audioFile.close();

    auto *multiPart = new QHttpMultiPart(QHttpMultiPart::FormDataType);
    auto addField = [multiPart](const QString &name, const QByteArray &value) {
        QHttpPart part;
        part.setHeader(QNetworkRequest::ContentDispositionHeader,
                       QStringLiteral("form-data; name=\"%1\"").arg(name));
        part.setBody(value);
        multiPart->append(part);
    };

    const QString model = m_job->config.openaiModel.trimmed().isEmpty()
                              ? QStringLiteral("gpt-4o-mini-transcribe")
                              : m_job->config.openaiModel.trimmed();
    addField(QStringLiteral("model"), model.toUtf8());
    addField(QStringLiteral("response_format"), QByteArrayLiteral("json"));

    if (m_job->language == QLatin1String("en") || m_job->language == QLatin1String("sv"))
        addField(QStringLiteral("language"), m_job->language.toUtf8());

    QStringList hints = m_job->config.vocabularyTerms;
    for (const ReplacementRule &rule : m_job->config.replacements) {
        if (!rule.to.isEmpty() && !hints.contains(rule.to))
            hints.append(rule.to);
    }
    QStringList sentHints;
    // gpt-4o-transcribe-diarize rejects the prompt parameter on /v1/audio/transcriptions.
    if (!hints.isEmpty() && !model.contains(QStringLiteral("diarize"), Qt::CaseInsensitive)) {
        sentHints = hints;
        addField(QStringLiteral("prompt"), hints.join(QStringLiteral(", ")).toUtf8());
    }

    const bool isMp3 = audioPath.endsWith(QStringLiteral(".mp3"), Qt::CaseInsensitive);
    QHttpPart filePart;
    filePart.setHeader(QNetworkRequest::ContentDispositionHeader,
                       isMp3 ? QStringLiteral("form-data; name=\"file\"; filename=\"audio.mp3\"")
                             : QStringLiteral("form-data; name=\"file\"; filename=\"audio.wav\""));
    filePart.setHeader(QNetworkRequest::ContentTypeHeader,
                       isMp3 ? QStringLiteral("audio/mpeg") : QStringLiteral("audio/wav"));
    filePart.setBody(audioBytes);
    multiPart->append(filePart);

    const QString baseUrl = m_job->config.openaiBaseUrl.trimmed().isEmpty()
                                ? QStringLiteral("https://api.openai.com/v1/audio/transcriptions")
                                : m_job->config.openaiBaseUrl.trimmed();
    QNetworkRequest request{QUrl(baseUrl)};
    request.setRawHeader("Authorization", QByteArrayLiteral("Bearer ") + apiKey.toUtf8());
    request.setTransferTimeout(60000);

    QNetworkReply *reply = m_nam.post(request, multiPart);
    multiPart->setParent(reply);
    m_activeReply = reply;

    connect(reply, &QNetworkReply::finished, this, [this, reply, model, twoStage, sentHints]() {
        if (reply != m_activeReply) {
            reply->deleteLater();
            return;
        }
        m_activeReply.clear();
        const int httpStatus = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QNetworkReply::NetworkError netErr = reply->error();
        const QString netErrStr = reply->errorString();
        const QByteArray body = reply->readAll();
        reply->deleteLater();

        if (!m_job)
            return;

        const QJsonDocument doc = QJsonDocument::fromJson(body);
        const QJsonObject obj = doc.object();

        if (netErr != QNetworkReply::NoError || httpStatus >= 400) {
            QString msg = obj.value(QStringLiteral("error")).toObject().value(QStringLiteral("message")).toString();
            if (msg.isEmpty())
                msg = netErrStr;
            failJob(QStringLiteral("OpenAI transcription failed: ") + msg);
            return;
        }

        const QString text = cleanModelOutput(obj.value(QStringLiteral("text")).toString());
        if (text.isEmpty() || isLikelyPromptEcho(text, sentHints)) {
            failJob(QStringLiteral("No speech detected in recording."));
            return;
        }

        m_job->usages.append(parseOpenAiUsage(obj, model, m_job->durationMs));
        m_job->rawText = text;
        if (twoStage)
            startStage2();
        else
            finishWithText(text);
    });
}

void Pipeline::runStage1Gemini(const QString &audioPath, const QString &apiKey, bool twoStage) {
    if (!m_job)
        return;

    QFile audioFile(audioPath);
    if (!audioFile.open(QIODevice::ReadOnly)) {
        failJob(QStringLiteral("Failed to read audio file: ") + audioFile.errorString());
        return;
    }
    const QByteArray audioBytes = audioFile.readAll();
    audioFile.close();

    const QString model = m_job->config.geminiModel.trimmed().isEmpty()
                              ? QStringLiteral("gemini-2.5-flash")
                              : m_job->config.geminiModel.trimmed();
    const QString prompt = buildGeminiAudioPrompt(m_job->mode, m_job->language, m_job->config.vocabularyTerms,
                                                  m_job->config.replacements, twoStage);

    const bool isOgg = audioPath.endsWith(QStringLiteral(".ogg"), Qt::CaseInsensitive);
    const QString mime = isOgg ? QStringLiteral("audio/ogg") : QStringLiteral("audio/wav");

    QJsonObject inlineData;
    inlineData.insert(QStringLiteral("mimeType"), mime);
    inlineData.insert(QStringLiteral("data"), QString::fromLatin1(audioBytes.toBase64()));

    QJsonArray parts;
    parts.append(QJsonObject{{QStringLiteral("text"), prompt}});
    parts.append(QJsonObject{{QStringLiteral("inlineData"), inlineData}});

    QJsonObject body;
    body.insert(QStringLiteral("contents"), QJsonArray{QJsonObject{{QStringLiteral("parts"), parts}}});

    const QUrl url(resolveGeminiBaseUrl(m_tools) + QStringLiteral("/models/")
                   + QString::fromUtf8(QUrl::toPercentEncoding(model)) + QStringLiteral(":generateContent"));
    QNetworkRequest request(url);
    request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    request.setRawHeader("x-goog-api-key", apiKey.toUtf8());
    request.setTransferTimeout(60000);

    QNetworkReply *reply = m_nam.post(request, QJsonDocument(body).toJson(QJsonDocument::Compact));
    m_activeReply = reply;

    connect(reply, &QNetworkReply::finished, this, [this, reply, model, twoStage]() {
        if (reply != m_activeReply) {
            reply->deleteLater();
            return;
        }
        m_activeReply.clear();
        const int httpStatus = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QNetworkReply::NetworkError netErr = reply->error();
        const QString netErrStr = reply->errorString();
        const QByteArray respBytes = reply->readAll();
        reply->deleteLater();

        if (!m_job)
            return;

        const QJsonDocument doc = QJsonDocument::fromJson(respBytes);
        const QJsonObject obj = doc.object();

        if (netErr != QNetworkReply::NoError || httpStatus >= 400) {
            QString msg = obj.value(QStringLiteral("error")).toObject().value(QStringLiteral("message")).toString();
            if (msg.isEmpty())
                msg = netErrStr;
            failJob(QStringLiteral("Gemini transcription failed: ") + msg);
            return;
        }

        const QString text = cleanModelOutput(extractGeminiResponseText(obj));
        if (text.isEmpty() || text.compare(QStringLiteral("[no speech]"), Qt::CaseInsensitive) == 0) {
            failJob(QStringLiteral("No speech detected in recording."));
            return;
        }

        m_job->usages.append(parseGeminiUsage(obj, model, m_job->durationMs));
        m_job->rawText = text;
        if (twoStage)
            startStage2();
        else
            finishWithText(text);
    });
}

void Pipeline::startStage2() {
    if (!m_job)
        return;

    emit stageChanged(QStringLiteral("processing"));

    const QString backend = m_job->postProcessBackend;
    const QString prompt = buildPostProcessPrompt(m_job->rawText, m_job->mode, m_job->language,
                                                  m_job->config.vocabularyTerms, m_job->config.replacements);

    if (backend == QLatin1String("gemini")) {
        const QString apiKey = resolveGeminiApiKey(m_job->config);
        if (apiKey.isEmpty()) {
            failJob(QStringLiteral("Gemini API key is not configured. Add it in Settings or set GEMINI_API_KEY."));
            return;
        }
        runStage2Gemini(prompt, apiKey);
        return;
    }

    if (backend == QLatin1String("agy")) {
        runAgyViaWorkerOrDirect(prompt, QString(), [this](bool ok, const QString &raw, const QString &err,
                                                         const TokenUsage &usage) {
            if (!m_job)
                return;
            if (!ok) {
                failJob(err);
                return;
            }
            const QString output = cleanModelOutput(raw);
            if (output.isEmpty()) {
                failJob(QStringLiteral("agy returned empty output."));
                return;
            }
            TokenUsage recorded = usage;
            recorded.backend = QStringLiteral("agy");
            if (recorded.model.isEmpty()) {
                const QString cfgModel = m_job->config.agyModel.trimmed();
                recorded.model = cfgModel.isEmpty() ? QStringLiteral("agy-default") : cfgModel;
            }
            m_job->usages.append(recorded);
            finishWithText(output);
        });
        return;
    }

    auto *proc = new QProcess(this);
    m_activeProcess = proc;

    QString program;
    QStringList args;

    if (backend == QLatin1String("codex")) {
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
             << QStringLiteral("--json")
             << QStringLiteral("-o") << m_job->codexOutFile
             << QStringLiteral("-C") << m_job->tempDir->path();
        if (!m_job->config.codexModel.trimmed().isEmpty())
            args << QStringLiteral("-m") << m_job->config.codexModel.trimmed();
#ifdef Q_OS_WIN
        args << QStringLiteral("-");
#else
        args << prompt;
#endif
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
            [this, proc, program](int exitCode, QProcess::ExitStatus exitStatus) {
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
                QFile outFile(m_job->codexOutFile);
                if (outFile.open(QIODevice::ReadOnly))
                    output = cleanModelOutput(QString::fromUtf8(outFile.readAll()));
                if (output.isEmpty()) {
                    // Extract final agent_message if Codex printed JSONL events to stdout.
                    for (const QByteArray &line : stdOut.split('\n')) {
                        const QByteArray trimmed = line.trimmed();
                        if (trimmed.isEmpty())
                            continue;
                        const QJsonDocument doc = QJsonDocument::fromJson(trimmed);
                        if (!doc.isObject())
                            continue;
                        const QJsonObject itemObj = doc.object().value(QStringLiteral("item")).toObject();
                        if (itemObj.value(QStringLiteral("type")).toString() == QLatin1String("agent_message")) {
                            const QString text = cleanModelOutput(itemObj.value(QStringLiteral("text")).toString());
                            if (!text.isEmpty())
                                output = text;
                        }
                    }
                }
                if (output.isEmpty())
                    output = cleanModelOutput(QString::fromUtf8(stdOut));

                if (output.isEmpty()) {
                    failJob(QStringLiteral("%1 returned empty output.").arg(program));
                    return;
                }

                m_job->usages.append(parseCodexUsage(stdOut, stdErr, m_job->config.codexModel));
                finishWithText(output);
            });

    configureSubprocess(proc, program, args);
    proc->start(program, args);
#ifdef Q_OS_WIN
    proc->write(prompt.toUtf8());
#endif
    proc->closeWriteChannel();
    attachProcessTimeout(proc, kSubprocessTimeoutMs, [this, program]() {
        failJob(QStringLiteral("%1 timed out.").arg(program));
    });
}

void Pipeline::runStage2Gemini(const QString &prompt, const QString &apiKey) {
    if (!m_job)
        return;

    const QString model = m_job->config.geminiModel.trimmed().isEmpty()
                              ? QStringLiteral("gemini-2.5-flash")
                              : m_job->config.geminiModel.trimmed();

    QJsonObject body;
    body.insert(QStringLiteral("contents"),
                QJsonArray{QJsonObject{{QStringLiteral("parts"),
                                        QJsonArray{QJsonObject{{QStringLiteral("text"), prompt}}}}}});

    const QUrl url(resolveGeminiBaseUrl(m_tools) + QStringLiteral("/models/")
                   + QString::fromUtf8(QUrl::toPercentEncoding(model)) + QStringLiteral(":generateContent"));
    QNetworkRequest request(url);
    request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    request.setRawHeader("x-goog-api-key", apiKey.toUtf8());
    request.setTransferTimeout(60000);

    QNetworkReply *reply = m_nam.post(request, QJsonDocument(body).toJson(QJsonDocument::Compact));
    m_activeReply = reply;

    connect(reply, &QNetworkReply::finished, this, [this, reply, model]() {
        if (reply != m_activeReply) {
            reply->deleteLater();
            return;
        }
        m_activeReply.clear();
        const int httpStatus = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QNetworkReply::NetworkError netErr = reply->error();
        const QString netErrStr = reply->errorString();
        const QByteArray respBytes = reply->readAll();
        reply->deleteLater();

        if (!m_job)
            return;

        const QJsonDocument doc = QJsonDocument::fromJson(respBytes);
        const QJsonObject obj = doc.object();

        if (netErr != QNetworkReply::NoError || httpStatus >= 400) {
            QString msg = obj.value(QStringLiteral("error")).toObject().value(QStringLiteral("message")).toString();
            if (msg.isEmpty())
                msg = netErrStr;
            failJob(QStringLiteral("Gemini post-processing failed: ") + msg);
            return;
        }

        const QString output = cleanModelOutput(extractGeminiResponseText(obj));
        if (output.isEmpty()) {
            failJob(QStringLiteral("Gemini returned empty output."));
            return;
        }

        m_job->usages.append(parseGeminiUsage(obj, model, 0));
        finishWithText(output);
    });
}

void Pipeline::runAgyViaWorkerOrDirect(
    const QString &prompt, const QString &audioPath,
    std::function<void(bool ok, const QString &text, const QString &error, const TokenUsage &usage)> onDone) {
    if (!m_job)
        return;

    const QString sockDir = !m_tools.workerRuntimeDir.isEmpty()
                                ? m_tools.workerRuntimeDir
                                : ((!m_tools.workerSocketPath.isEmpty()
                                    && (m_tools.workerSocketPath.contains(QLatin1Char('/'))
                                        || m_tools.workerSocketPath.contains(QLatin1Char('\\'))))
                                       ? QFileInfo(m_tools.workerSocketPath).absolutePath()
                                       : QString());
    auto pathUnderDir = [](const QString &filePath, const QString &dirPath) -> bool {
        if (dirPath.isEmpty())
            return false;
        const QString cleanFile = QDir::cleanPath(QFileInfo(filePath).absoluteFilePath());
        QString cleanDir = QDir::cleanPath(QFileInfo(dirPath).absoluteFilePath());
        if (!cleanDir.endsWith(QLatin1Char('/')))
            cleanDir.append(QLatin1Char('/'));
#ifdef Q_OS_WIN
        return cleanFile.startsWith(cleanDir, Qt::CaseInsensitive);
#else
        return cleanFile.startsWith(cleanDir);
#endif
    };
    const bool audioAccessible = audioPath.isEmpty()
                                 || pathUnderDir(audioPath, sockDir)
                                 || pathUnderDir(audioPath, QDir::tempPath());

    if (m_tools.workerSocketPath.isEmpty() || !audioAccessible) {
        runDirectAgy(prompt, audioPath, std::move(onDone));
        return;
    }

    auto *sock = new QLocalSocket(this);
    m_activeSocket = sock;

    auto finishedFlag = std::make_shared<bool>(false);
    auto buffer = std::make_shared<QByteArray>();

    auto *timer = new QTimer(sock);
    timer->setSingleShot(true);
    timer->setInterval(kWorkerReplyTimeoutMs);

    auto cleanupSocket = [this, sock, timer]() {
        timer->stop();
        if (m_activeSocket == sock)
            m_activeSocket.clear();
        sock->disconnect(this);
        sock->deleteLater();
    };

    connect(timer, &QTimer::timeout, this, [this, finishedFlag, cleanupSocket, prompt, audioPath, onDone]() {
        if (*finishedFlag)
            return;
        *finishedFlag = true;
        cleanupSocket();
        runDirectAgy(prompt, audioPath, onDone);
    });

    connect(sock, &QLocalSocket::connected, this, [this, sock, timer, prompt]() {
        if (!m_job)
            return;
        timer->start();
        QJsonObject req;
        req.insert(QStringLiteral("model"), m_job->config.agyModel.trimmed());
        req.insert(QStringLiteral("prompt"), prompt);
        sock->write(QJsonDocument(req).toJson(QJsonDocument::Compact) + "\n");
        sock->flush();
    });

    auto handleReplyBytes = [finishedFlag, cleanupSocket, buffer, prompt, audioPath, onDone, this]() {
        if (*finishedFlag)
            return;
        const qsizetype nl = buffer->indexOf('\n');
        const QByteArray payload = (nl >= 0) ? buffer->left(nl).trimmed() : buffer->trimmed();
        if (payload.isEmpty())
            return;

        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(payload, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject()) {
            *finishedFlag = true;
            cleanupSocket();
            runDirectAgy(prompt, audioPath, onDone);
            return;
        }

        *finishedFlag = true;
        cleanupSocket();
        const QJsonObject obj = doc.object();
        TokenUsage usage;
        const QJsonObject uObj = obj.value(QStringLiteral("usage")).toObject();
        if (!uObj.isEmpty()) {
            usage.inputTokens = uObj.value(QStringLiteral("input_tokens")).toInteger(
                uObj.value(QStringLiteral("prompt_tokens")).toInteger());
            usage.outputTokens = uObj.value(QStringLiteral("output_tokens")).toInteger(
                uObj.value(QStringLiteral("completion_tokens")).toInteger());
            usage.totalTokens = uObj.value(QStringLiteral("total_tokens")).toInteger();
            if (usage.totalTokens <= 0)
                usage.totalTokens = usage.inputTokens + usage.outputTokens;
        }
        onDone(obj.value(QStringLiteral("ok")).toBool(), obj.value(QStringLiteral("text")).toString(),
               obj.value(QStringLiteral("error")).toString(), usage);
    };

    connect(sock, &QLocalSocket::readyRead, this, [sock, buffer, handleReplyBytes]() {
        buffer->append(sock->readAll());
        if (buffer->contains('\n'))
            handleReplyBytes();
    });

    connect(sock, &QLocalSocket::disconnected, this, [sock, buffer, finishedFlag, cleanupSocket, handleReplyBytes,
                                                       prompt, audioPath, onDone, this]() {
        buffer->append(sock->readAll());
        if (!buffer->trimmed().isEmpty()) {
            handleReplyBytes();
            return;
        }
        if (*finishedFlag)
            return;
        *finishedFlag = true;
        cleanupSocket();
        runDirectAgy(prompt, audioPath, onDone);
    });

    connect(sock, &QLocalSocket::errorOccurred, this,
            [this, sock, buffer, finishedFlag, cleanupSocket, handleReplyBytes, prompt, audioPath,
             onDone](QLocalSocket::LocalSocketError err) {
                buffer->append(sock->readAll());
                if (!buffer->trimmed().isEmpty()) {
                    handleReplyBytes();
                    return;
                }
                if (err == QLocalSocket::PeerClosedError)
                    return;
                if (*finishedFlag || !m_job)
                    return;
                *finishedFlag = true;
                cleanupSocket();
                runDirectAgy(prompt, audioPath, onDone);
            });

    sock->connectToServer(m_tools.workerSocketPath);
}

void Pipeline::runDirectAgy(
    const QString &prompt, const QString &audioPath,
    std::function<void(bool ok, const QString &text, const QString &error, const TokenUsage &usage)> onDone) {
    if (!m_job)
        return;

    auto *proc = new QProcess(this);
    m_activeProcess = proc;

    QStringList args;
    args << QStringLiteral("--output-format") << QStringLiteral("text")
         << QStringLiteral("--disable-slash-commands")
         << QStringLiteral("--dangerously-skip-permissions")
         << QStringLiteral("--print-timeout") << QStringLiteral("90s");
    if (!audioPath.isEmpty())
        args << QStringLiteral("--add-dir") << QFileInfo(audioPath).absolutePath();
    if (!m_job->config.agyModel.trimmed().isEmpty())
        args << QStringLiteral("--model") << m_job->config.agyModel.trimmed();
    args << QStringLiteral("--print") << prompt;

    connect(proc, &QProcess::errorOccurred, this, [this, proc, onDone](QProcess::ProcessError err) {
        if (proc != m_activeProcess)
            return;
        if (err == QProcess::FailedToStart) {
            m_activeProcess = nullptr;
            proc->deleteLater();
            onDone(false, {}, QStringLiteral("Failed to start %1: %2").arg(m_tools.agy, proc->errorString()), {});
        }
    });

    connect(proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, proc, onDone](int exitCode, QProcess::ExitStatus exitStatus) {
                if (proc != m_activeProcess) {
                    proc->deleteLater();
                    return;
                }
                const QByteArray stdOut = proc->readAllStandardOutput();
                const QByteArray stdErr = proc->readAllStandardError();
                m_activeProcess = nullptr;
                proc->deleteLater();

                if (exitStatus != QProcess::NormalExit || exitCode != 0) {
                    onDone(false, {}, formatProcessError(m_tools.agy, exitCode, exitStatus, stdOut, stdErr), {});
                    return;
                }
                onDone(true, QString::fromUtf8(stdOut), {}, {});
            });

    QString agyProg = m_tools.agy;
    configureSubprocess(proc, agyProg, args);
    proc->start(agyProg, args);
    proc->closeWriteChannel();
    attachProcessTimeout(proc, kSubprocessTimeoutMs, [onDone, prog = m_tools.agy]() {
        onDone(false, {}, QStringLiteral("%1 timed out.").arg(prog), {});
    });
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
    result.usages = m_job->usages;

    const bool doPaste = m_job->doPaste;
    const QString textToDeliver = result.finalText;

    if (!doPaste) {
        releaseJob();
        emit finished(result);
        return;
    }

    const quint64 gen = m_jobGeneration;
    deliverText(textToDeliver, true, [this, gen, result]() {
        if (gen != m_jobGeneration || !m_job)
            return;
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
    if (m_activeReply) {
        QNetworkReply *reply = m_activeReply;
        m_activeReply.clear();
        reply->disconnect(this);
        reply->abort();
        reply->deleteLater();
    }
    if (m_activeSocket) {
        QLocalSocket *sock = m_activeSocket;
        m_activeSocket.clear();
        sock->disconnect(this);
        sock->abort();
        sock->deleteLater();
    }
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

void Pipeline::cleanupDelivery() {
    if (m_deliveryTimer) {
        m_deliveryTimer->stop();
        m_deliveryTimer->deleteLater();
        m_deliveryTimer.clear();
    }
    if (m_deliveryProcess) {
        QProcess *proc = m_deliveryProcess;
        m_deliveryProcess.clear();
        disconnect(proc, nullptr, this, nullptr);
        if (proc->state() != QProcess::NotRunning) {
            proc->kill();
            proc->waitForFinished(300);
        }
        proc->deleteLater();
    }
}

void Pipeline::attachProcessTimeout(QProcess *proc, int timeoutMs, std::function<void()> onTimeout) {
    auto *timer = new QTimer(proc);
    timer->setSingleShot(true);
    timer->setInterval(timeoutMs);
    connect(timer, &QTimer::timeout, this, [this, proc, onTimeout]() {
        if (proc != m_activeProcess || proc->state() == QProcess::NotRunning)
            return;
        m_activeProcess = nullptr;
        disconnect(proc, nullptr, this, nullptr);
        proc->kill();
        proc->waitForFinished(300);
        proc->deleteLater();
        if (onTimeout)
            onTimeout();
    });
    timer->start();
}

void Pipeline::releaseJob() {
    if (m_job && !m_job->compressedAudioPath.isEmpty())
        QFile::remove(m_job->compressedAudioPath);
    m_job.reset();
    m_locker.reset();
}

void Pipeline::deliverText(const QString &text, bool autoPaste, std::function<void()> onDone) {
    cleanupDelivery();

    const quint64 gen = m_jobGeneration;
    auto doneOnce = std::make_shared<bool>(false);
    auto complete = [this, gen, doneOnce, onDone]() {
        if (*doneOnce || gen != m_jobGeneration)
            return;
        *doneOnce = true;
        if (onDone)
            onDone();
    };

#ifdef Q_OS_WIN
    // Preserve unit-test mocks when tests override m_tools.wlCopy to a custom script path.
    if (m_tools.wlCopy == QLatin1String("wl-copy")) {
        if (!setWinClipboardText(text) || !autoPaste) {
            complete();
            return;
        }
        auto *delayTimer = new QTimer(this);
        delayTimer->setSingleShot(true);
        delayTimer->setInterval(80);
        m_deliveryTimer = delayTimer;
        connect(delayTimer, &QTimer::timeout, this, [this, gen, delayTimer, complete]() {
            if (m_deliveryTimer == delayTimer)
                m_deliveryTimer.clear();
            delayTimer->deleteLater();
            if (gen != m_jobGeneration)
                return;
            sendWinPasteShortcut();
            complete();
        });
        delayTimer->start();
        return;
    }
#endif

    auto *copyProc = new QProcess(this);
    m_deliveryProcess = copyProc;
    // wl-copy forks a background process that inherits stdout/stderr; redirect
    // them to null so finished() fires as soon as wl-copy forks.
    copyProc->setStandardOutputFile(QProcess::nullDevice());
    copyProc->setStandardErrorFile(QProcess::nullDevice());

    const bool hasHyprland = m_tools.forceHyprlandPaste || qEnvironmentVariableIsSet("HYPRLAND_INSTANCE_SIGNATURE");

    auto triggerPaste = [this, gen, autoPaste, hasHyprland, complete]() {
        if (!autoPaste || !hasHyprland || gen != m_jobGeneration) {
            complete();
            return;
        }
        auto *delayTimer = new QTimer(this);
        delayTimer->setSingleShot(true);
        delayTimer->setInterval(80);
        m_deliveryTimer = delayTimer;
        connect(delayTimer, &QTimer::timeout, this, [this, gen, delayTimer, complete]() {
            if (m_deliveryTimer == delayTimer)
                m_deliveryTimer.clear();
            delayTimer->deleteLater();
            if (gen != m_jobGeneration)
                return;
            auto *pasteProc = new QProcess(this);
            m_deliveryProcess = pasteProc;
            pasteProc->setStandardOutputFile(QProcess::nullDevice());
            pasteProc->setStandardErrorFile(QProcess::nullDevice());
            auto *pasteTimeout = new QTimer(pasteProc);
            pasteTimeout->setSingleShot(true);
            pasteTimeout->setInterval(kDeliveryTimeoutMs);
            connect(pasteTimeout, &QTimer::timeout, this, [this, pasteProc, complete]() {
                if (m_deliveryProcess != pasteProc)
                    return;
                m_deliveryProcess.clear();
                disconnect(pasteProc, nullptr, this, nullptr);
                if (pasteProc->state() != QProcess::NotRunning) {
                    pasteProc->kill();
                    pasteProc->waitForFinished(200);
                }
                pasteProc->deleteLater();
                complete();
            });
            pasteTimeout->start();
            connect(pasteProc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
                    [this, pasteProc, pasteTimeout, complete](int, QProcess::ExitStatus) {
                        pasteTimeout->stop();
                        if (m_deliveryProcess == pasteProc)
                            m_deliveryProcess.clear();
                        pasteProc->deleteLater();
                        complete();
                    });
            connect(pasteProc, &QProcess::errorOccurred, this,
                    [this, pasteProc, pasteTimeout, complete](QProcess::ProcessError err) {
                        if (err != QProcess::FailedToStart)
                            return;
                        pasteTimeout->stop();
                        if (m_deliveryProcess == pasteProc)
                            m_deliveryProcess.clear();
                        pasteProc->deleteLater();
                        complete();
                    });
            QString pasteProg = m_tools.hyprctl;
            QStringList pasteArgs{QStringLiteral("dispatch"), QStringLiteral("o.universal_paste")};
            configureSubprocess(pasteProc, pasteProg, pasteArgs);
            pasteProc->start(pasteProg, pasteArgs);
        });
        delayTimer->start();
    };

    auto *copyTimeout = new QTimer(copyProc);
    copyTimeout->setSingleShot(true);
    copyTimeout->setInterval(kDeliveryTimeoutMs);
    connect(copyTimeout, &QTimer::timeout, this, [this, copyProc, complete]() {
        if (m_deliveryProcess != copyProc)
            return;
        m_deliveryProcess.clear();
        disconnect(copyProc, nullptr, this, nullptr);
        if (copyProc->state() != QProcess::NotRunning) {
            copyProc->kill();
            copyProc->waitForFinished(200);
        }
        copyProc->deleteLater();
        complete();
    });
    copyTimeout->start();

    connect(copyProc, &QProcess::started, this, [copyProc, text]() {
        copyProc->write(text.toUtf8());
        copyProc->closeWriteChannel();
    });
    connect(copyProc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, copyProc, copyTimeout, triggerPaste, complete](int exitCode, QProcess::ExitStatus exitStatus) {
                copyTimeout->stop();
                if (m_deliveryProcess == copyProc)
                    m_deliveryProcess.clear();
                copyProc->deleteLater();
                if (exitStatus != QProcess::NormalExit || exitCode != 0) {
                    complete();
                    return;
                }
                triggerPaste();
            });
    connect(copyProc, &QProcess::errorOccurred, this,
            [this, copyProc, copyTimeout, complete](QProcess::ProcessError err) {
                if (err != QProcess::FailedToStart)
                    return;
                copyTimeout->stop();
                if (m_deliveryProcess == copyProc)
                    m_deliveryProcess.clear();
                copyProc->deleteLater();
                complete();
            });

    QString copyProg = m_tools.wlCopy;
    QStringList copyArgs;
    configureSubprocess(copyProc, copyProg, copyArgs);
    copyProc->start(copyProg, copyArgs);
}

void Pipeline::sendNotification(const QString &title, const QString &body, int timeoutMs) const {
#ifdef Q_OS_WIN
    Q_UNUSED(title);
    Q_UNUSED(body);
    Q_UNUSED(timeoutMs);
#else
    QStringList args;
    args << QStringLiteral("-a") << QStringLiteral("Vox")
         << QStringLiteral("-r") << QStringLiteral("94821")
         << QStringLiteral("-t") << QString::number(timeoutMs)
         << title << body;
    QProcess::startDetached(m_tools.notifySend, args);
#endif
}

void Pipeline::ensureWarmWorker(const Store &store, const AppConfig &config, const QString &voxBin) {
    if (config.transcriptionBackend != QLatin1String("agy")
        && config.postProcessBackend != QLatin1String("agy"))
        return;
    if (voxBin.isEmpty())
        return;

    QLocalSocket probe;
    probe.connectToServer(store.workerSocketPath());
    if (probe.waitForConnected(50)) {
        probe.disconnectFromServer();
        return;
    }
    startDetachedHidden(voxBin, {QStringLiteral("worker")});
}

namespace {

QStringList buildGlowArgs(const AppConfig &config, const QString &state, const QString &modeName = {},
                          const QString &message = {}, int timeoutMs = 0, bool preview = false) {
    QStringList args{QStringLiteral("glow"),
                     QStringLiteral("--phase"), state,
                     QStringLiteral("--intensity"), QString::number(qBound(0.10, config.glowIntensity, 1.00), 'f', 2),
                     QStringLiteral("--inset"), QString::number(qBound(0.0, config.glowInset, 40.0), 'f', 1),
                     QStringLiteral("--top-margin"), QString::number(config.glowTopMargin),
                     QStringLiteral("--bottom-margin"), QString::number(config.glowBottomMargin),
                     QStringLiteral("--corner"), QString::number(qBound(0.0, config.glowCornerRadius, 120.0), 'f', 1),
                     QStringLiteral("--border-scale"), QString::number(qBound(0.30, config.glowBorderScale, 1.30), 'f', 2),
                     QStringLiteral("--orbit-speed"), QString::number(qBound(0.05, config.glowOrbitSpeed, 1.50), 'f', 2),
                     QStringLiteral("--fade-ms"), QString::number(qBound(200, config.glowFadeMs, 2500))};
    if (preview)
        args << QStringLiteral("--preview");
    if (!modeName.isEmpty())
        args << QStringLiteral("--mode") << modeName;
    if (!message.isEmpty())
        args << QStringLiteral("--message") << message;
    if (timeoutMs > 0)
        args << QStringLiteral("--timeout") << QString::number(timeoutMs);
    return args;
}

} // namespace

void Pipeline::prewarmGlow(const Store &store, const AppConfig &config, const QString &voxBin) {
    if (!config.borderGlow || voxBin.isEmpty())
        return;
#ifndef Q_OS_WIN
    if (qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        && qEnvironmentVariableIsEmpty("DISPLAY")
        && qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        return;
#endif

    QLocalSocket sock;
    sock.connectToServer(store.glowSocketPath());
    if (sock.waitForConnected(25)) {
        sock.disconnectFromServer();
        return;
    }

    startDetachedHidden(voxBin, buildGlowArgs(config, QStringLiteral("hidden")));
}

void Pipeline::shutdownGlow(const Store &store) {
    QLocalSocket sock;
    sock.connectToServer(store.glowSocketPath());
    if (sock.waitForConnected(30)) {
        sock.write("{\"phase\":\"shutdown\"}\n");
        sock.flush();
        sock.waitForBytesWritten(30);
        sock.disconnectFromServer();
    }
}

void Pipeline::setGlowState(const Store &store, const AppConfig &config, const QString &voxBin,
                            const QString &state, const QString &modeName,
                            const QString &message, int timeoutMs, bool preview) {
    if (!config.borderGlow && state != QLatin1String("hide") && !preview)
        return;
#ifndef Q_OS_WIN
    if (qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        && qEnvironmentVariableIsEmpty("DISPLAY")
        && qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        return;
#endif

    QJsonObject req;
    req.insert(QStringLiteral("phase"), state);
    if (!modeName.isEmpty())
        req.insert(QStringLiteral("mode"), modeName);
    if (!message.isEmpty())
        req.insert(QStringLiteral("message"), message);
    req.insert(QStringLiteral("intensity"), qBound(0.10, config.glowIntensity, 1.00));
    req.insert(QStringLiteral("inset"), qBound(0.0, config.glowInset, 40.0));
    req.insert(QStringLiteral("topMargin"), config.glowTopMargin);
    req.insert(QStringLiteral("bottomMargin"), config.glowBottomMargin);
    req.insert(QStringLiteral("cornerRadius"), qBound(0.0, config.glowCornerRadius, 120.0));
    req.insert(QStringLiteral("borderScale"), qBound(0.30, config.glowBorderScale, 1.30));
    req.insert(QStringLiteral("orbitSpeed"), qBound(0.05, config.glowOrbitSpeed, 1.50));
    req.insert(QStringLiteral("fadeMs"), qBound(200, config.glowFadeMs, 2500));
    if (preview)
        req.insert(QStringLiteral("preview"), true);
    if (timeoutMs > 0)
        req.insert(QStringLiteral("timeoutMs"), timeoutMs);

    const QString desiredPath = store.glowDesiredPath();

    QLocalSocket sock;
    sock.connectToServer(store.glowSocketPath());
    if (sock.waitForConnected(40)) {
        if (QFile::exists(desiredPath))
            QFile::remove(desiredPath);
        sock.write(QJsonDocument(req).toJson(QJsonDocument::Compact) + "\n");
        sock.flush();
        sock.waitForBytesWritten(40);
        sock.disconnectFromServer();
        return;
    }

    if (state == QLatin1String("hide")) {
        QDir().mkpath(QFileInfo(desiredPath).absolutePath());
        QSaveFile desired(desiredPath);
        desired.setDirectWriteFallback(false);
        if (desired.open(QIODevice::WriteOnly)) {
            QJsonObject d;
            d.insert(QStringLiteral("phase"), QStringLiteral("hide"));
            d.insert(QStringLiteral("tsMs"), QDateTime::currentMSecsSinceEpoch());
            desired.write(QJsonDocument(d).toJson(QJsonDocument::Compact));
            desired.commit();
        }
        return;
    }

    if (!voxBin.isEmpty()) {
        if (QFile::exists(desiredPath))
            QFile::remove(desiredPath);
        startDetachedHidden(voxBin, buildGlowArgs(config, state, modeName, message, timeoutMs, preview));
    }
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
    state.waitingPid = obj.value(QStringLiteral("waitingPid")).toInteger();
    state.forceStop = obj.value(QStringLiteral("forceStop")).toBool(false);
    return state;
}

bool Pipeline::writeRecordingState(const QString &statePath, const RecordingState &state, QString *error) {
    const QFileInfo info(statePath);
    QDir().mkpath(info.absolutePath());
    QJsonObject obj;
    obj.insert(QStringLiteral("pid"), state.pid);
    obj.insert(QStringLiteral("wavPath"), state.wavPath);
    obj.insert(QStringLiteral("startedAtMs"), state.startedAtMs);
    obj.insert(QStringLiteral("waitingPid"), state.waitingPid);
    obj.insert(QStringLiteral("forceStop"), state.forceStop);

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
#ifdef Q_OS_WIN
    HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, static_cast<DWORD>(pid));
    if (!hProc)
        return GetLastError() == ERROR_ACCESS_DENIED;
    DWORD exitCode = 0;
    const BOOL ok = GetExitCodeProcess(hProc, &exitCode);
    CloseHandle(hProc);
    return ok && exitCode == STILL_ACTIVE;
#else
    if (::kill(static_cast<pid_t>(pid), 0) == 0)
        return true;
    return errno == EPERM;
#endif
}

bool Pipeline::isRecordingProcessAlive(const RecordingState &state) {
    if (!state.valid() || !isProcessAlive(state.pid))
        return false;
#ifdef Q_OS_WIN
    HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, static_cast<DWORD>(state.pid));
    if (!hProc)
        return false;
    const QString cmdLine = queryProcessCommandLineWin(hProc);
    CloseHandle(hProc);
    if (cmdLine.isEmpty())
        return false;
    const QString cleanCmd = QDir::fromNativeSeparators(cmdLine);
    const QString cleanWav = QDir::fromNativeSeparators(state.wavPath);
    return cleanCmd.contains(cleanWav, Qt::CaseInsensitive)
           || cleanCmd.contains(state.wavPath, Qt::CaseInsensitive);
#else
    QFile cmdline(QStringLiteral("/proc/%1/cmdline").arg(state.pid));
    if (cmdline.open(QIODevice::ReadOnly)) {
        const QByteArray raw = cmdline.readAll();
        if (raw.isEmpty() || !raw.contains(state.wavPath.toUtf8()))
            return false;
    }
    return true;
#endif
}

bool Pipeline::startDetachedRecording(const QString &statePath, const QString &wavPath, const QString &pwRecordBin,
                                      QString *error) {
    QDir().mkpath(QFileInfo(wavPath).absolutePath());
    QFile::remove(wavPath);

    qint64 pid = 0;
#ifdef Q_OS_WIN
    const QString recProgram = (pwRecordBin == QLatin1String("pw-record") || pwRecordBin.isEmpty())
                                   ? QCoreApplication::applicationFilePath()
                                   : pwRecordBin;
    const QStringList recArgs = (pwRecordBin == QLatin1String("pw-record") || pwRecordBin.isEmpty())
                                    ? QStringList{QStringLiteral("--headless-rec"), wavPath}
                                    : QStringList{wavPath};
    const bool ok = startDetachedHidden(recProgram, recArgs, &pid);
#else
    const bool ok = QProcess::startDetached(
        pwRecordBin,
        {QStringLiteral("--latency"), QStringLiteral("20ms"), QStringLiteral("--format"), QStringLiteral("s16"),
         QStringLiteral("--rate"), QStringLiteral("16000"), QStringLiteral("--channels"), QStringLiteral("1"), wavPath},
        QString(), &pid);
#endif
    if (!ok || pid <= 0) {
        if (error)
            *error = QStringLiteral("Failed to launch ") + pwRecordBin;
        return false;
    }

    RecordingState state;
    state.pid = pid;
    state.wavPath = wavPath;
    state.startedAtMs = QDateTime::currentMSecsSinceEpoch();
    if (!writeRecordingState(statePath, state, error)) {
#ifdef Q_OS_WIN
        HANDLE hProc = OpenProcess(PROCESS_TERMINATE, FALSE, static_cast<DWORD>(pid));
        if (hProc) {
            TerminateProcess(hProc, 1);
            CloseHandle(hProc);
        }
#else
        ::kill(static_cast<pid_t>(pid), SIGTERM);
        QThread::msleep(50);
        if (isProcessAlive(pid))
            ::kill(static_cast<pid_t>(pid), SIGKILL);
#endif
        QFile::remove(wavPath);
        return false;
    }
    return true;
}

bool Pipeline::stopDetachedRecorder(const RecordingState &state, QString *error) {
    if (!isRecordingProcessAlive(state)) {
        if (error)
            *error = QStringLiteral("Recorder process is not running.");
        return false;
    }
    return stopDetachedRecorder(state.pid, error);
}

bool Pipeline::stopDetachedRecorder(qint64 pid, QString *error) {
    if (!isProcessAlive(pid)) {
        if (error)
            *error = QStringLiteral("Recorder process is not running.");
        return false;
    }

    // Brief grace delay so the final spoken syllables flush through the audio backend.
    QThread::msleep(kStopTailGraceMs);

#ifdef Q_OS_WIN
    {
        QLocalSocket stopSock;
        stopSock.connectToServer(headlessRecStopPipeName(pid));
        if (stopSock.waitForConnected(250)) {
            stopSock.write("stop\n");
            stopSock.flush();
            stopSock.waitForBytesWritten(250);
            stopSock.disconnectFromServer();
        }
    }

    for (int i = 0; i < 75; ++i) {
        if (!isProcessAlive(pid))
            return true;
        QThread::msleep(20);
    }

    HANDLE hProc = OpenProcess(PROCESS_TERMINATE, FALSE, static_cast<DWORD>(pid));
    if (!hProc) {
        if (error)
            *error = QStringLiteral("Failed to signal recorder process.");
        return false;
    }
    TerminateProcess(hProc, 1);
    CloseHandle(hProc);
    return true;
#else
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
#endif
}

bool Pipeline::isTerminalWindowClass(const QString &className, const QString &exeName) {
    const QString cls = className.trimmed().toLower();
    if (cls == QLatin1String("cascadia_hosting_window_class")
        || cls == QLatin1String("consolewindowclass")
        || cls == QLatin1String("mintty")
        || cls == QLatin1String("org.wezfurlong.wezterm")
        || cls == QLatin1String("alacritty")
        || cls == QLatin1String("ghostty"))
        return true;

    const QString exe = exeName.trimmed().toLower();
    return exe == QLatin1String("windowsterminal.exe")
           || exe == QLatin1String("wt.exe")
           || exe == QLatin1String("wezterm-gui.exe")
           || exe == QLatin1String("alacritty.exe")
           || exe == QLatin1String("mintty.exe")
           || exe == QLatin1String("ghostty.exe");
}

void Pipeline::configureSubprocess(QProcess *proc, QString &program, QStringList &args) {
#ifdef Q_OS_WIN
    if (proc) {
        proc->setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *cpArgs) {
            cpArgs->flags |= CREATE_NO_WINDOW;
        });
    }
    const QFileInfo progInfo(program);
    if (progInfo.isRelative() && !program.contains(QLatin1Char('/')) && !program.contains(QLatin1Char('\\'))) {
        const QString appDir = QCoreApplication::applicationDirPath();
        const QStringList candidates = {
            appDir + QLatin1Char('/') + program + QStringLiteral(".exe"),
            appDir + QLatin1Char('/') + program,
        };
        bool foundLocal = false;
        for (const QString &cand : candidates) {
            if (QFileInfo::exists(cand)) {
                program = cand;
                foundLocal = true;
                break;
            }
        }
        if (!foundLocal) {
            const QString found = QStandardPaths::findExecutable(program);
            if (!found.isEmpty())
                program = found;
        }
    }
    const QString lower = program.toLower();
    if (lower.endsWith(QLatin1String(".cmd")) || lower.endsWith(QLatin1String(".bat"))) {
        QStringList wrapped{QStringLiteral("/d"), QStringLiteral("/c"), QDir::toNativeSeparators(program)};
        wrapped.append(args);
        args = wrapped;
        program = QStringLiteral("cmd.exe");
    }
#else
    Q_UNUSED(proc);
    Q_UNUSED(program);
    Q_UNUSED(args);
#endif
}

bool Pipeline::startDetachedHidden(const QString &program, const QStringList &args, qint64 *pid) {
#ifdef Q_OS_WIN
    QProcess proc;
    QString finalProg = program;
    QStringList finalArgs = args;
    configureSubprocess(&proc, finalProg, finalArgs);
    proc.setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *cpArgs) {
        cpArgs->flags |= CREATE_NO_WINDOW;
        cpArgs->inheritHandles = false;
        if (cpArgs->startupInfo)
            cpArgs->startupInfo->dwFlags &= ~STARTF_USESTDHANDLES;
    });
    proc.setStandardInputFile(QProcess::nullDevice());
    proc.setStandardOutputFile(QProcess::nullDevice());
    proc.setStandardErrorFile(QProcess::nullDevice());
    proc.setProgram(finalProg);
    proc.setArguments(finalArgs);
    return proc.startDetached(pid);
#else
    return QProcess::startDetached(program, args, QString(), pid);
#endif
}

QString Pipeline::headlessRecStopPipeName(qint64 pid) {
    return QStringLiteral("vox-rec-stop-%1").arg(pid);
}

double Pipeline::wavTailRms(const QString &wavPath, int windowMs) {
    QFile file(wavPath);
    if (!file.open(QIODevice::ReadOnly))
        return 0.0;
    const qint64 totalSize = file.size();
    if (totalSize <= kMinWavBytes || windowMs <= 0)
        return 0.0;

    // Recording format is 16 kHz, 1 channel, 16-bit signed PCM (32000 bytes/s).
    const qint64 windowBytes = (static_cast<qint64>(32000) * windowMs) / 1000;
    qint64 startPos = qMax<qint64>(kMinWavBytes, totalSize - windowBytes);
    // Align to 2-byte sample boundary after the 44-byte RIFF header.
    startPos = kMinWavBytes + (((startPos - kMinWavBytes) + 1) & ~qint64(1));
    if (startPos >= totalSize)
        return 0.0;

    if (!file.seek(startPos))
        return 0.0;
    const QByteArray pcm = file.read(totalSize - startPos);
    const qsizetype sampleCount = pcm.size() / 2;
    if (sampleCount <= 0)
        return 0.0;

    double sumSq = 0.0;
    const auto *raw = reinterpret_cast<const uchar *>(pcm.constData());
    for (qsizetype i = 0; i < sampleCount; ++i) {
        const double sample = static_cast<double>(qFromLittleEndian<qint16>(raw + i * 2));
        sumSq += sample * sample;
    }
    return std::sqrt(sumSq / static_cast<double>(sampleCount));
}

double Pipeline::wavPeakWindowRms(const QString &wavPath, int windowMs) {
    QFile file(wavPath);
    if (!file.open(QIODevice::ReadOnly))
        return 0.0;
    const qint64 totalSize = file.size();
    if (totalSize <= kMinWavBytes)
        return 0.0;

    const QByteArray riffHdr = file.read(12);
    if (riffHdr.size() < 12 || riffHdr.left(4) != "RIFF" || riffHdr.mid(8, 4) != "WAVE")
        return -1.0;

    bool foundFmt = false;
    bool foundData = false;
    quint16 audioFormat = 0;
    quint16 channels = 1;
    quint32 sampleRate = 16000;
    quint16 bitsPerSample = 0;
    qint64 dataOffset = kMinWavBytes;
    qint64 dataSize = totalSize - kMinWavBytes;

    qint64 offset = 12;
    while (offset + 8 <= totalSize) {
        if (!file.seek(offset))
            break;
        const QByteArray ch = file.read(8);
        if (ch.size() < 8)
            break;
        const QByteArray id = ch.left(4);
        const quint32 chunkSize = qFromLittleEndian<quint32>(reinterpret_cast<const uchar *>(ch.constData() + 4));
        const qint64 payloadOffset = offset + 8;

        if (id == "fmt " && chunkSize >= 16 && payloadOffset + 16 <= totalSize) {
            const QByteArray fmt = file.read(16);
            if (fmt.size() == 16) {
                const auto *rawFmt = reinterpret_cast<const uchar *>(fmt.constData());
                audioFormat = qFromLittleEndian<quint16>(rawFmt);
                channels = qFromLittleEndian<quint16>(rawFmt + 2);
                sampleRate = qFromLittleEndian<quint32>(rawFmt + 4);
                bitsPerSample = qFromLittleEndian<quint16>(rawFmt + 14);
                foundFmt = true;
            }
        } else if (id == "data") {
            dataOffset = payloadOffset;
            dataSize = (chunkSize == 0) ? (totalSize - payloadOffset)
                                        : qMin<qint64>(chunkSize, totalSize - payloadOffset);
            foundData = true;
        }

        if (foundFmt && foundData)
            break;

        const qint64 step = (static_cast<qint64>(chunkSize) + 1) & ~qint64(1);
        if (step < 0 || payloadOffset + step <= offset)
            break;
        offset = payloadOffset + step;
    }

    if (!foundFmt || audioFormat != 1 || bitsPerSample != 16)
        return -1.0;
    if (!foundData) {
        dataOffset = kMinWavBytes;
        dataSize = totalSize - kMinWavBytes;
    }
    if (dataSize <= 1 || !file.seek(dataOffset))
        return 0.0;

    const qint64 effChannels = qMax<qint64>(1, channels);
    const qint64 effRate = qMax<qint64>(8000, sampleRate);
    const qint64 windowSamples = qMax<qint64>(1, (effRate * effChannels * qMax(1, windowMs)) / 1000);
    const qint64 chunkBytes = windowSamples * 2;

    double maxRms = 0.0;
    qint64 remaining = dataSize;
    while (remaining >= 2) {
        const QByteArray pcm = file.read(qMin(chunkBytes, remaining));
        if (pcm.size() < 2)
            break;
        remaining -= pcm.size();
        const qsizetype sampleCount = pcm.size() / 2;
        double sumSq = 0.0;
        const auto *raw = reinterpret_cast<const uchar *>(pcm.constData());
        for (qsizetype i = 0; i < sampleCount; ++i) {
            const double sample = static_cast<double>(qFromLittleEndian<qint16>(raw + i * 2));
            sumSq += sample * sample;
        }
        const double rms = std::sqrt(sumSq / static_cast<double>(sampleCount));
        if (rms > maxRms)
            maxRms = rms;
    }
    return maxRms;
}

bool Pipeline::isLikelyHardwareHoldTimeout(qint64 elapsedMs, const QString &wavPath) {
    return elapsedMs >= 8500 && elapsedMs <= 9450 && wavTailRms(wavPath, 600) >= 100.0;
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

QString Pipeline::buildGeminiAudioPrompt(const Mode &mode, const QString &language,
                                         const QStringList &terms, const QList<ReplacementRule> &replacements,
                                         bool verbatimOnly) {
    QStringList lines;
    if (verbatimOnly) {
        lines << QStringLiteral("Transcribe the attached spoken audio faithfully word-for-word.");
    } else {
        lines << QStringLiteral("Transcribe the attached spoken audio and apply the \"%1\" mode instructions below.")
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

bool Pipeline::isLikelyPromptEcho(const QString &text, const QStringList &hints) {
    if (hints.size() < 2)
        return false;

    static const QRegularExpression nonWordRe(QStringLiteral("[^\\p{L}\\p{N}]+"));
    auto tokenize = [](const QString &s) -> QStringList {
        QStringList out;
        const QStringList parts = s.split(nonWordRe, Qt::SkipEmptyParts);
        for (const QString &p : parts)
            out.append(p.toLower());
        return out;
    };

    const QStringList textTokens = tokenize(text);
    if (textTokens.size() < 2)
        return false;

    QStringList hintTokens;
    QSet<QString> hintTokenSet;
    for (const QString &hint : hints) {
        const QStringList parts = tokenize(hint);
        for (const QString &tok : parts) {
            hintTokens.append(tok);
            hintTokenSet.insert(tok);
        }
    }
    if (hintTokenSet.isEmpty())
        return false;

    if (textTokens == hintTokens)
        return true;

    for (const QString &tok : textTokens) {
        if (!hintTokenSet.contains(tok))
            return false;
    }
    return textTokens.size() >= qMin<qsizetype>(3, hintTokens.size());
}

QString Pipeline::shellQuote(const QString &arg) {
    QString quoted = arg;
    quoted.replace(QStringLiteral("'"), QStringLiteral("'\\''"));
    return QLatin1Char('\'') + quoted + QLatin1Char('\'');
}

TokenUsage Pipeline::parseOpenAiUsage(const QJsonObject &responseObj, const QString &model, int fallbackDurationMs) {
    TokenUsage usage;
    usage.backend = QStringLiteral("openai");
    usage.model = model.trimmed().isEmpty() ? QStringLiteral("gpt-4o-mini-transcribe") : model.trimmed();

    const QJsonObject uObj = responseObj.value(QStringLiteral("usage")).toObject();
    usage.inputTokens = uObj.value(QStringLiteral("input_tokens")).toInteger(
        uObj.value(QStringLiteral("prompt_tokens")).toInteger());
    usage.outputTokens = uObj.value(QStringLiteral("output_tokens")).toInteger(
        uObj.value(QStringLiteral("completion_tokens")).toInteger());
    usage.totalTokens = uObj.value(QStringLiteral("total_tokens")).toInteger();

    const QJsonObject details = uObj.value(QStringLiteral("input_token_details")).toObject();
    usage.audioInputTokens = details.value(QStringLiteral("audio_tokens")).toInteger();
    usage.textInputTokens = details.value(QStringLiteral("text_tokens")).toInteger();

    if (usage.totalTokens <= 0)
        usage.totalTokens = usage.inputTokens + usage.outputTokens;

    const double seconds = uObj.value(QStringLiteral("seconds")).toDouble(
        responseObj.value(QStringLiteral("duration")).toDouble(0.0));
    usage.audioSeconds = seconds > 0.0 ? seconds : (fallbackDurationMs > 0 ? fallbackDurationMs / 1000.0 : 0.0);
    return usage;
}

TokenUsage Pipeline::parseGeminiUsage(const QJsonObject &responseObj, const QString &model, int fallbackDurationMs) {
    TokenUsage usage;
    usage.backend = QStringLiteral("gemini");
    usage.model = model.trimmed().isEmpty() ? QStringLiteral("gemini-2.5-flash") : model.trimmed();

    const QJsonObject meta = responseObj.value(QStringLiteral("usageMetadata")).toObject();
    usage.inputTokens = meta.value(QStringLiteral("promptTokenCount")).toInteger(
        meta.value(QStringLiteral("prompt_token_count")).toInteger());
    const qint64 candidatesTok = meta.value(QStringLiteral("candidatesTokenCount")).toInteger(
        meta.value(QStringLiteral("candidates_token_count")).toInteger());
    const qint64 thoughtsTok = meta.value(QStringLiteral("thoughtsTokenCount")).toInteger(
        meta.value(QStringLiteral("thoughts_token_count")).toInteger());
    usage.outputTokens = candidatesTok + thoughtsTok;
    usage.totalTokens = meta.value(QStringLiteral("totalTokenCount")).toInteger(
        meta.value(QStringLiteral("total_token_count")).toInteger());
    if (usage.totalTokens <= 0)
        usage.totalTokens = usage.inputTokens + usage.outputTokens;

    QJsonArray details = meta.value(QStringLiteral("promptTokensDetails")).toArray();
    if (details.isEmpty())
        details = meta.value(QStringLiteral("prompt_tokens_details")).toArray();
    for (const QJsonValue &val : details) {
        const QJsonObject d = val.toObject();
        const QString modality = d.value(QStringLiteral("modality")).toString().toUpper();
        const qint64 count = d.value(QStringLiteral("tokenCount")).toInteger(
            d.value(QStringLiteral("token_count")).toInteger());
        if (modality == QLatin1String("AUDIO"))
            usage.audioInputTokens += count;
        else if (modality == QLatin1String("TEXT"))
            usage.textInputTokens += count;
    }

    usage.audioSeconds = fallbackDurationMs > 0 ? fallbackDurationMs / 1000.0 : 0.0;
    return usage;
}

TokenUsage Pipeline::parseCodexUsage(const QByteArray &stdOut, const QByteArray &stdErr,
                                     const QString &fallbackModel) {
    TokenUsage usage;
    usage.backend = QStringLiteral("codex");
    usage.model = fallbackModel.trimmed().isEmpty() ? QStringLiteral("codex-default") : fallbackModel.trimmed();

    for (const QByteArray &line : stdOut.split('\n')) {
        const QByteArray trimmed = line.trimmed();
        if (trimmed.isEmpty() || !trimmed.startsWith('{'))
            continue;
        const QJsonDocument doc = QJsonDocument::fromJson(trimmed);
        if (!doc.isObject())
            continue;
        const QJsonObject obj = doc.object();
        const QString lineModel = obj.value(QStringLiteral("model")).toString().trimmed();
        if (!lineModel.isEmpty())
            usage.model = lineModel;

        const QJsonObject uObj = obj.value(QStringLiteral("usage")).toObject();
        if (!uObj.isEmpty()) {
            const qint64 inTok = uObj.value(QStringLiteral("input_tokens")).toInteger(
                uObj.value(QStringLiteral("prompt_tokens")).toInteger());
            const qint64 cachedTok = uObj.value(QStringLiteral("cached_input_tokens")).toInteger();
            const qint64 outTok = uObj.value(QStringLiteral("output_tokens")).toInteger(
                uObj.value(QStringLiteral("completion_tokens")).toInteger());
            const qint64 totalTok = uObj.value(QStringLiteral("total_tokens")).toInteger();
            usage.inputTokens += inTok;
            usage.textInputTokens += qMax<qint64>(0, inTok - cachedTok);
            usage.outputTokens += outTok;
            usage.totalTokens += totalTok > 0 ? totalTok : (inTok + outTok);
        }
    }

    if (usage.totalTokens == 0 && !stdErr.isEmpty()) {
        const QRegularExpression re(QStringLiteral("tokens used\\s*\\n?\\s*([0-9][0-9,]*)"),
                                    QRegularExpression::CaseInsensitiveOption);
        const QRegularExpressionMatch m = re.match(QString::fromUtf8(stdErr));
        if (m.hasMatch()) {
            QString num = m.captured(1);
            num.remove(QLatin1Char(','));
            usage.totalTokens = num.toLongLong();
        }
    }

    if (usage.totalTokens <= 0)
        usage.totalTokens = usage.inputTokens + usage.outputTokens;
    return usage;
}

QUrl Pipeline::openAiModelsEndpointFromBase(const QString &baseUrl) {
    QString trimmed = baseUrl.trimmed();
    if (trimmed.isEmpty())
        trimmed = QStringLiteral("https://api.openai.com/v1/audio/transcriptions");
    QUrl url(trimmed);
    QString path = url.path();
    while (path.endsWith(QLatin1Char('/')))
        path.chop(1);
    if (path.endsWith(QStringLiteral("/audio/transcriptions")))
        path.chop(QStringLiteral("/audio/transcriptions").size());
    else if (path.endsWith(QStringLiteral("/audio/translations")))
        path.chop(QStringLiteral("/audio/translations").size());
    else if (path.endsWith(QStringLiteral("/transcriptions")))
        path.chop(QStringLiteral("/transcriptions").size());
    else if (path.endsWith(QStringLiteral("/models")))
        return url;
    path += QStringLiteral("/models");
    url.setPath(path);
    url.setQuery(QString());
    return url;
}

QStringList Pipeline::filterAndSortOpenAiVoiceModels(const QJsonDocument &doc, const QString &currentModel) {
    const QJsonArray arr = doc.object().value(QStringLiteral("data")).toArray();
    QStringList allIds;
    QStringList voiceIds;

    auto isUnsupportedForTranscriptions = [](const QString &lower) -> bool {
        return lower.contains(QStringLiteral("realtime"))
               || lower.contains(QStringLiteral("live"))
               || lower.contains(QStringLiteral("tts"))
               || lower.contains(QStringLiteral("audio-preview"))
               || lower.startsWith(QStringLiteral("gpt-audio"));
    };

    auto rankOf = [](const QString &id) -> int {
        const QString lower = id.toLower();
        if (lower == QLatin1String("gpt-transcribe"))
            return 0;
        if (lower == QLatin1String("gpt-4o-transcribe"))
            return 1;
        if (lower == QLatin1String("gpt-4o-mini-transcribe"))
            return 2;
        if (lower == QLatin1String("whisper-1"))
            return 3;
        if (lower == QLatin1String("gpt-4o-transcribe-diarize"))
            return 4;
        if (lower.contains(QStringLiteral("transcribe")))
            return 5;
        if (lower.contains(QStringLiteral("whisper")))
            return 6;
        if (lower.contains(QStringLiteral("stt")) || lower.contains(QStringLiteral("asr")))
            return 7;
        return 100;
    };

    auto familyOf = [](const QString &id) -> int {
        const QString lower = id.toLower();
        if (lower.contains(QStringLiteral("diarize")))
            return 2;
        if (lower.contains(QStringLiteral("mini")) && lower.contains(QStringLiteral("transcribe")))
            return 1;
        if (lower.contains(QStringLiteral("transcribe")))
            return 0;
        if (lower.contains(QStringLiteral("whisper")))
            return 3;
        return 4;
    };

    for (const QJsonValue &val : arr) {
        const QString id = val.toObject().value(QStringLiteral("id")).toString().trimmed();
        if (id.isEmpty() || allIds.contains(id))
            continue;
        allIds.append(id);
        const QString lower = id.toLower();
        if (isUnsupportedForTranscriptions(lower))
            continue;
        if (rankOf(id) < 100)
            voiceIds.append(id);
    }

    QStringList result;
    if (voiceIds.isEmpty()) {
        result = allIds;
        std::sort(result.begin(), result.end(), [&](const QString &a, const QString &b) {
            const int ra = rankOf(a);
            const int rb = rankOf(b);
            if (ra != rb)
                return ra < rb;
            return a < b;
        });
    } else {
        struct OpenAiCandidate {
            QString name;
            QString lower;
            int family = 4;
            int major = 0;
            int minor = 0;
            bool isCanonicalAlias = false;
            bool isDated = false;
        };

        static const QRegularExpression datedSuffixRe(QStringLiteral("-\\d{4}-\\d{2}-\\d{2}$"));
        static const QRegularExpression versionRe(QStringLiteral("(?:(?:gpt|whisper)-|-v)(\\d+)(?:\\.(\\d+))?"));

        QSet<QString> lowerVoiceSet;
        for (const QString &id : std::as_const(voiceIds))
            lowerVoiceSet.insert(id.toLower());

        QHash<int, QList<OpenAiCandidate>> buckets;
        for (const QString &id : std::as_const(voiceIds)) {
            const QString lower = id.toLower();
            const QRegularExpressionMatch dm = datedSuffixRe.match(lower);
            if (dm.hasMatch()) {
                const QString base = lower.left(dm.capturedStart());
                if (lowerVoiceSet.contains(base))
                    continue;
            }
            OpenAiCandidate c;
            c.name = id;
            c.lower = lower;
            c.family = familyOf(id);
            const QRegularExpressionMatch vm = versionRe.match(lower);
            if (vm.hasMatch()) {
                c.major = vm.captured(1).toInt();
                c.minor = vm.captured(2).isEmpty() ? 0 : vm.captured(2).toInt();
            }
            c.isCanonicalAlias = (lower == QLatin1String("gpt-transcribe"));
            c.isDated = dm.hasMatch();
            buckets[c.family].append(c);
        }

        for (int fam : {0, 1, 3, 2, 4}) {
            QList<OpenAiCandidate> &group = buckets[fam];
            std::sort(group.begin(), group.end(), [](const OpenAiCandidate &a, const OpenAiCandidate &b) {
                if (a.isCanonicalAlias != b.isCanonicalAlias)
                    return a.isCanonicalAlias;
                if (a.major != b.major)
                    return a.major > b.major;
                if (a.minor != b.minor)
                    return a.minor > b.minor;
                if (a.isDated != b.isDated)
                    return !a.isDated;
                if (a.name.size() != b.name.size())
                    return a.name.size() < b.name.size();
                return a.name > b.name;
            });
            for (int i = 0; i < group.size() && i < 2; ++i)
                result.append(group.at(i).name);
        }
    }

    const QString cur = currentModel.trimmed();
    if (!cur.isEmpty() && !result.contains(cur))
        result.prepend(cur);
    return result;
}

QStringList Pipeline::filterAndSortGeminiModels(const QJsonDocument &doc, const QString &currentModel) {
    const QJsonArray arr = doc.object().value(QStringLiteral("models")).toArray();

    struct Candidate {
        QString name;
        QString lower;
        int family = 10;
        int major = 0;
        int minor = 0;
        int elementRank = 5;
        bool isLatest = false;
        bool isPreview = false;
    };

    static const QRegularExpression versionRe(QStringLiteral("^gemini-(\\d+)(?:\\.(\\d+))?"));
    static const QRegularExpression previewSuffixRe(
        QStringLiteral("-preview(?:-\\d{2,4}(?:-\\d{2,4})?(?:-\\d{2})?)?$"));
    QHash<int, QList<Candidate>> buckets;
    QSet<QString> seenNames;

    auto familyOf = [](const QString &lower, int major) -> int {
        if (lower.contains(QStringLiteral("transcribe")))
            return 0;
        if (lower.contains(QStringLiteral("flash-lite")))
            return 1;
        if (lower.contains(QStringLiteral("flash")))
            return 2;
        if (major == 4)
            return 3;
        return 10;
    };

    auto elementRankOf = [](const QString &lower) -> int {
        if (lower.contains(QStringLiteral("hydrogen")))
            return 0;
        if (lower.contains(QStringLiteral("neon")))
            return 1;
        if (lower.contains(QStringLiteral("carbon")))
            return 2;
        return 5;
    };

    for (const QJsonValue &val : arr) {
        const QJsonObject m = val.toObject();
        QString name = m.value(QStringLiteral("name")).toString().trimmed();
        if (name.startsWith(QStringLiteral("models/")))
            name = name.mid(QStringLiteral("models/").size());
        if (name.isEmpty() || seenNames.contains(name))
            continue;
        const QString lower = name.toLower();
        if (!lower.contains(QStringLiteral("gemini")))
            continue;
        if (lower.contains(QStringLiteral("embedding")) || lower.contains(QStringLiteral("imagen"))
            || lower.contains(QStringLiteral("veo")) || lower.contains(QStringLiteral("-tts"))
            || lower.contains(QStringLiteral("-image")) || lower.contains(QStringLiteral("nano-banana"))
            || lower.contains(QStringLiteral("omni")) || lower.contains(QStringLiteral("robotics"))
            || lower.contains(QStringLiteral("computer-use")) || lower.contains(QStringLiteral("customtools"))
            || lower.contains(QStringLiteral("argon")) || lower.endsWith(QStringLiteral("-pro"))
            || lower.contains(QStringLiteral("-pro-")))
            continue;

        const QJsonArray methods = m.value(QStringLiteral("supportedGenerationMethods")).toArray();
        bool supportsGenerate = methods.isEmpty();
        for (const QJsonValue &mv : methods) {
            if (mv.toString() == QLatin1String("generateContent")) {
                supportsGenerate = true;
                break;
            }
        }
        if (!supportsGenerate)
            continue;

        seenNames.insert(name);
        Candidate c;
        c.name = name;
        c.lower = lower;
        const QRegularExpressionMatch vm = versionRe.match(lower);
        if (vm.hasMatch()) {
            c.major = vm.captured(1).toInt();
            c.minor = vm.captured(2).isEmpty() ? 0 : vm.captured(2).toInt();
        }
        c.family = familyOf(lower, c.major);
        if (c.family == 3)
            c.elementRank = elementRankOf(lower);
        c.isLatest = lower.endsWith(QStringLiteral("-latest"));
        c.isPreview = lower.contains(QStringLiteral("-preview"));
        buckets[c.family].append(c);
    }

    QStringList models;
    for (int fam : {0, 1, 2, 3, 10}) {
        const QList<Candidate> &raw = buckets[fam];
        if (raw.isEmpty())
            continue;

        bool hasNonLatest = false;
        QSet<QString> familyLowerNames;
        for (const Candidate &c : raw) {
            if (!c.isLatest)
                hasNonLatest = true;
            familyLowerNames.insert(c.lower);
        }

        QList<Candidate> filtered;
        filtered.reserve(raw.size());
        for (const Candidate &c : raw) {
            if (hasNonLatest && c.isLatest)
                continue;
            const QRegularExpressionMatch pm = previewSuffixRe.match(c.lower);
            if (pm.hasMatch()) {
                const QString stableBase = c.lower.left(pm.capturedStart());
                if (familyLowerNames.contains(stableBase))
                    continue;
            }
            filtered.append(c);
        }

        std::sort(filtered.begin(), filtered.end(), [](const Candidate &a, const Candidate &b) {
            if (a.major != b.major)
                return a.major > b.major;
            if (a.minor != b.minor)
                return a.minor > b.minor;
            if (a.isPreview != b.isPreview)
                return !a.isPreview;
            if (a.elementRank != b.elementRank)
                return a.elementRank < b.elementRank;
            if (a.name.size() != b.name.size())
                return a.name.size() < b.name.size();
            return a.name > b.name;
        });

        for (int i = 0; i < filtered.size() && i < 2; ++i)
            models.append(filtered.at(i).name);
    }

    const QString cur = currentModel.trimmed();
    if (!cur.isEmpty() && !models.contains(cur))
        models.prepend(cur);
    return models;
}

QString Pipeline::modelPriceHint(const QString &backend, const QString &model, bool audioInput) {
    const QString low = model.trimmed().toLower();
    if (low.isEmpty())
        return {};

    if (backend == QLatin1String("gemini")) {
        if (low == QLatin1String("gemini-3.5-transcribe")) {
            return audioInput ? QStringLiteral("$2.00/1M audio in • $12.00/1M out (~$0.005/min)")
                              : QStringLiteral("$2.00/1M audio in • $12.00/1M out (audio STT model)");
        }
        if (low == QLatin1String("gemini-2.5-flash-lite")) {
            return audioInput ? QStringLiteral("$0.30/1M audio in • $0.40/1M out (~$0.0005/min)")
                              : QStringLiteral("$0.10/1M text in • $0.40/1M out");
        }
        if (low == QLatin1String("gemini-3.1-flash-lite") || low == QLatin1String("gemini-3.1-flash-lite-preview")) {
            return audioInput ? QStringLiteral("$0.50/1M audio in • $1.50/1M out (~$0.001/min)")
                              : QStringLiteral("$0.25/1M text in • $1.50/1M out");
        }
        if (low == QLatin1String("gemini-3.5-flash-lite")) {
            return audioInput ? QStringLiteral("$0.30/1M in • $2.50/1M out (~$0.0009/min)")
                              : QStringLiteral("$0.30/1M text in • $2.50/1M out");
        }
        if (low == QLatin1String("gemini-2.5-flash")) {
            return audioInput ? QStringLiteral("$1.00/1M audio in • $2.50/1M out (~$0.002/min)")
                              : QStringLiteral("$0.30/1M text in • $2.50/1M out");
        }
        if (low == QLatin1String("gemini-3-flash-preview")) {
            return audioInput ? QStringLiteral("$1.00/1M audio in • $3.00/1M out (~$0.002/min)")
                              : QStringLiteral("$0.50/1M text in • $3.00/1M out");
        }
        if (low == QLatin1String("gemini-3.8-flash") || low == QLatin1String("gemini-3.6-flash")) {
            return audioInput ? QStringLiteral("$0.75/1M in • $3.75/1M out (promo through Dec 2026)")
                              : QStringLiteral("$0.75/1M text in • $3.75/1M out (promo through Dec 2026)");
        }
        if (low == QLatin1String("gemini-4-hydrogen")) {
            return audioInput ? QStringLiteral("$1.50/1M in • $7.50/1M out (incl. thinking)")
                              : QStringLiteral("$1.50/1M text in • $7.50/1M out (incl. thinking)");
        }
        if (low == QLatin1String("gemini-3.1-pro-preview")) {
            return audioInput ? QStringLiteral("$2.00/1M in • $12.00/1M out (incl. thinking)")
                              : QStringLiteral("$2.00/1M text in • $12.00/1M out (incl. thinking)");
        }
        if (low == QLatin1String("gemini-4-neon")) {
            return audioInput ? QStringLiteral("$3.00/1M in • $15.00/1M out (incl. thinking)")
                              : QStringLiteral("$3.00/1M text in • $15.00/1M out (incl. thinking)");
        }
        if (low == QLatin1String("gemini-4-carbon") || low == QLatin1String("gemini-4-argon")) {
            return audioInput ? QStringLiteral("$4.00/1M in • $20.00/1M out (incl. thinking)")
                              : QStringLiteral("$4.00/1M text in • $20.00/1M out (incl. thinking)");
        }
        return {};
    }

    if (backend == QLatin1String("openai")) {
        if (low == QLatin1String("gpt-transcribe"))
            return QStringLiteral("~$0.0045/min");
        if (low.startsWith(QStringLiteral("gpt-4o-mini-transcribe")))
            return QStringLiteral("$3.00/1M audio in • $5.00/1M out (~$0.003/min)");
        if (low.startsWith(QStringLiteral("gpt-4o-transcribe")))
            return QStringLiteral("$6.00/1M audio in • $10.00/1M out (~$0.006/min)");
        if (low == QLatin1String("whisper-1"))
            return QStringLiteral("$0.006/min");
        return {};
    }

    return {};
}

QString Pipeline::compactPreview(const QString &text, int maxChars) {
    QString preview = text.simplified();
    if (preview.size() > maxChars && maxChars > 3)
        preview = preview.left(maxChars - 3) + QStringLiteral("...");
    return preview;
}
