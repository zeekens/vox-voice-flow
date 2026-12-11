#pragma once

#include "store.h"

#include <QEventLoopLocker>
#include <QLocalSocket>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QTemporaryDir>
#include <QTimer>
#include <functional>
#include <memory>

#ifdef Q_OS_WIN
#include <QAudioSource>
#include <QFile>
#include <QIODevice>
#endif

struct ToolPaths {
    QString pwRecord = QStringLiteral("pw-record");
    QString ffmpeg = QStringLiteral("ffmpeg");
    QString agy = QStringLiteral("agy");
    QString codex = QStringLiteral("codex");
    QString superwhisper = QStringLiteral("superwhisper");
    QString wlCopy = QStringLiteral("wl-copy");
    QString hyprctl = QStringLiteral("hyprctl");
    QString notifySend = QStringLiteral("notify-send");
    QString workerSocketPath;
    QString workerRuntimeDir;
    QString geminiBaseUrl;
    bool forceHyprlandPaste = false;
};

struct RecordingState {
    qint64 pid = 0;
    QString wavPath;
    qint64 startedAtMs = 0;
    qint64 waitingPid = 0;
    bool forceStop = false;

    bool valid() const { return pid > 0 && !wavPath.isEmpty(); }
};

struct PipelineResult {
    bool ok = false;
    QString rawText;
    QString finalText;
    QString error;
    QString modeId;
    QString modeName;
    QString language;
    QString transcriptionBackend;
    QString postProcessBackend;
    int durationMs = 0;
    QList<TokenUsage> usages;
};

// Async dictation recording and two-stage agy/codex processing pipeline.
class Pipeline : public QObject {
    Q_OBJECT

public:
    explicit Pipeline(const ToolPaths &tools = {}, QObject *parent = nullptr);
    ~Pipeline() override;

    void setTools(const ToolPaths &tools) { m_tools = tools; }
    ToolPaths tools() const { return m_tools; }
    void setHoldEventLoop(bool hold) { m_holdEventLoop = hold; }

    bool isRecording() const;
    bool isBusy() const;

    void startRecording(const QString &wavPath, const QString &glowSocket = {});
    void stopRecording();
    void cancel();

    void runAudioPipeline(const QString &wavPath, const AppConfig &config, const QString &modeOverride = {},
                          const QString &langOverride = {}, bool doPaste = true, int durationMs = 0);
    void runTextPipeline(const QString &rawText, const AppConfig &config, const QString &modeOverride = {},
                         const QString &backendOverride = {}, const QString &langOverride = {},
                         bool doPaste = false);

    void deliverText(const QString &text, bool autoPaste, std::function<void()> onDone = {});
    void sendNotification(const QString &title, const QString &body, int timeoutMs = 3000) const;

    // Warm worker, border glow, and detached CLI recording helpers.
    static void ensureWarmWorker(const Store &store, const AppConfig &config, const QString &voxBin);
    static void prewarmGlow(const Store &store, const AppConfig &config, const QString &voxBin);
    static void shutdownGlow(const Store &store);
    static void setGlowState(const Store &store, const AppConfig &config, const QString &voxBin,
                             const QString &state, const QString &modeName = {},
                             const QString &message = {}, int timeoutMs = 0, bool preview = false);
    static RecordingState readRecordingState(const QString &statePath);
    static bool writeRecordingState(const QString &statePath, const RecordingState &state, QString *error = nullptr);
    static void clearRecordingState(const QString &statePath);
    static bool isProcessAlive(qint64 pid);
    static bool isRecordingProcessAlive(const RecordingState &state);
    static bool startDetachedRecording(const QString &statePath, const QString &wavPath,
                                       const QString &pwRecordBin = QStringLiteral("pw-record"),
                                       QString *error = nullptr);
    static bool stopDetachedRecorder(qint64 pid, QString *error = nullptr);
    static bool stopDetachedRecorder(const RecordingState &state, QString *error = nullptr);
    static double wavTailRms(const QString &wavPath, int windowMs);
    static double wavPeakWindowRms(const QString &wavPath, int windowMs = 100);
    static bool isLikelyHardwareHoldTimeout(qint64 elapsedMs, const QString &wavPath);
    static bool isTerminalWindowClass(const QString &className, const QString &exeName = {});
    static void configureSubprocess(QProcess *proc, QString &program, QStringList &args);
    static bool startDetachedHidden(const QString &program, const QStringList &args, qint64 *pid = nullptr);
    static QString headlessRecStopPipeName(qint64 pid);

    // Pure prompt and text helpers.
    static QString buildLanguageDirective(const QString &language);
    static QString buildVocabularySection(const QStringList &terms, const QList<ReplacementRule> &replacements);
    static QString buildAgyAudioPrompt(const QString &wavPath, const Mode &mode, const QString &language,
                                       const QStringList &terms, const QList<ReplacementRule> &replacements,
                                       bool verbatimOnly);
    static QString buildGeminiAudioPrompt(const Mode &mode, const QString &language,
                                          const QStringList &terms, const QList<ReplacementRule> &replacements,
                                          bool verbatimOnly);
    static QString buildPostProcessPrompt(const QString &rawText, const Mode &mode, const QString &language,
                                          const QStringList &terms, const QList<ReplacementRule> &replacements);
    static QString cleanModelOutput(const QString &raw);
    static bool isLikelyPromptEcho(const QString &text, const QStringList &hints);
    static QString shellQuote(const QString &arg);
    static TokenUsage parseOpenAiUsage(const QJsonObject &responseObj, const QString &model,
                                       int fallbackDurationMs = 0);
    static TokenUsage parseGeminiUsage(const QJsonObject &responseObj, const QString &model,
                                       int fallbackDurationMs = 0);
    static TokenUsage parseCodexUsage(const QByteArray &stdOut, const QByteArray &stdErr,
                                      const QString &fallbackModel);
    static QStringList filterAndSortOpenAiVoiceModels(const QJsonDocument &doc, const QString &currentModel = {});
    static QStringList filterAndSortGeminiModels(const QJsonDocument &doc, const QString &currentModel = {});
    static QUrl openAiModelsEndpointFromBase(const QString &baseUrl);
    static QString modelPriceHint(const QString &backend, const QString &model, bool audioInput = true);
    static QString compactPreview(const QString &text, int maxChars = 130);

signals:
    void recordingStarted();
    void recordingStopped(const QString &wavPath, int durationMs);
    void recordingFailed(const QString &error);
    void stageChanged(const QString &stage);
    void finished(const PipelineResult &result);

private:
    struct Job {
        AppConfig config;
        Mode mode;
        QString language;
        QString wavPath;
        QString compressedAudioPath;
        QString rawText;
        QString finalText;
        QString transcriptionBackend;
        QString postProcessBackend;
        int durationMs = 0;
        bool doPaste = false;
        std::unique_ptr<QTemporaryDir> tempDir;
        QString codexOutFile;
        QList<TokenUsage> usages;
    };

    void startStage1();
    void runStage1Agy(const QString &audioPath, bool twoStage);
    void runStage1OpenAi(const QString &audioPath, const QString &apiKey, bool twoStage);
    void runStage1Gemini(const QString &audioPath, const QString &apiKey, bool twoStage);
    void startStage2();
    void runStage2Gemini(const QString &prompt, const QString &apiKey);
    void runAgyViaWorkerOrDirect(
        const QString &prompt, const QString &audioPath,
        std::function<void(bool ok, const QString &text, const QString &error, const TokenUsage &usage)> onDone);
    void runDirectAgy(
        const QString &prompt, const QString &audioPath,
        std::function<void(bool ok, const QString &text, const QString &error, const TokenUsage &usage)> onDone);
    void finishWithText(const QString &text);
    void failJob(const QString &error);
    void cleanupActiveProcess();
    void cleanupDelivery();
    void attachProcessTimeout(QProcess *proc, int timeoutMs, std::function<void()> onTimeout);
    void releaseJob();

    ToolPaths m_tools;
    bool m_holdEventLoop = false;
    bool m_stoppingRecording = false;
    QString m_recordingWavPath;
    qint64 m_recordingStartedMs = 0;
    QProcess *m_recordProcess = nullptr;
    QProcess *m_activeProcess = nullptr;
    QPointer<QLocalSocket> m_activeSocket;
    QPointer<QProcess> m_deliveryProcess;
    QPointer<QTimer> m_deliveryTimer;
    quint64 m_jobGeneration = 0;
    QNetworkAccessManager m_nam;
    QPointer<QNetworkReply> m_activeReply;
    std::unique_ptr<Job> m_job;
    std::unique_ptr<QEventLoopLocker> m_locker;
#ifdef Q_OS_WIN
    void finishWindowsRecording(const QString &wavPath, int durationMs);
    QAudioSource *m_audioSource = nullptr;
    QIODevice *m_audioIo = nullptr;
    QFile *m_wavFile = nullptr;
    qint64 m_wavDataBytes = 0;
#endif
};
