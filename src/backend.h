#pragma once

#include "pipeline.h"
#include "store.h"

#include <QFileSystemWatcher>
#include <QLocalServer>
#include <QNetworkAccessManager>
#include <QObject>
#include <QTimer>
#include <QVariantList>

// Bridges Vox's persistent configuration, history, IPC, and async dictation
// pipeline to the Qt Quick UI.
class Backend : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY statusChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY statusChanged)
    Q_PROPERTY(QString statusPhase READ statusPhase NOTIFY statusChanged)
    Q_PROPERTY(QString statusDetail READ statusDetail NOTIFY statusChanged)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY statusChanged)
    Q_PROPERTY(int elapsedSeconds READ elapsedSeconds NOTIFY elapsedSecondsChanged)

    Q_PROPERTY(QString activeModeId READ activeModeId NOTIFY configChanged)
    Q_PROPERTY(QString activeModeName READ activeModeName NOTIFY configChanged)
    Q_PROPERTY(QString language READ language NOTIFY configChanged)
    Q_PROPERTY(QString transcriptionBackend READ transcriptionBackend NOTIFY configChanged)
    Q_PROPERTY(QString postProcessBackend READ postProcessBackend NOTIFY configChanged)
    Q_PROPERTY(QString agyModel READ agyModel NOTIFY configChanged)
    Q_PROPERTY(QString codexModel READ codexModel NOTIFY configChanged)
    Q_PROPERTY(QString openaiApiKey READ openaiApiKey NOTIFY configChanged)
    Q_PROPERTY(QString openaiModel READ openaiModel NOTIFY configChanged)
    Q_PROPERTY(QString openaiBaseUrl READ openaiBaseUrl NOTIFY configChanged)
    Q_PROPERTY(bool openaiKeyFromEnv READ openaiKeyFromEnv CONSTANT)
    Q_PROPERTY(QString geminiApiKey READ geminiApiKey NOTIFY configChanged)
    Q_PROPERTY(QString geminiModel READ geminiModel NOTIFY configChanged)
    Q_PROPERTY(bool geminiKeyFromEnv READ geminiKeyFromEnv CONSTANT)
    Q_PROPERTY(QString customSttCommand READ customSttCommand NOTIFY configChanged)
    Q_PROPERTY(bool autoPaste READ autoPaste NOTIFY configChanged)
    Q_PROPERTY(bool notifyOnEvents READ notifyOnEvents NOTIFY configChanged)
    Q_PROPERTY(bool borderGlow READ borderGlow NOTIFY configChanged)
    Q_PROPERTY(double glowIntensity READ glowIntensity NOTIFY configChanged)
    Q_PROPERTY(double glowInset READ glowInset NOTIFY configChanged)
    Q_PROPERTY(int glowTopMargin READ glowTopMargin NOTIFY configChanged)
    Q_PROPERTY(int glowBottomMargin READ glowBottomMargin NOTIFY configChanged)
    Q_PROPERTY(int maxGlowMargin READ maxGlowMargin CONSTANT)
    Q_PROPERTY(double glowCornerRadius READ glowCornerRadius NOTIFY configChanged)
    Q_PROPERTY(double glowBorderScale READ glowBorderScale NOTIFY configChanged)
    Q_PROPERTY(double glowOrbitSpeed READ glowOrbitSpeed NOTIFY configChanged)
    Q_PROPERTY(int glowFadeMs READ glowFadeMs NOTIFY configChanged)
    Q_PROPERTY(bool glowPreviewActive READ glowPreviewActive NOTIFY glowPreviewChanged)
    Q_PROPERTY(QString glowPreviewPhase READ glowPreviewPhase NOTIFY glowPreviewChanged)
    Q_PROPERTY(QString pttKey READ pttKey NOTIFY configChanged)
    Q_PROPERTY(QString pttKey2 READ pttKey2 NOTIFY configChanged)
    Q_PROPERTY(QString toggleHotkey READ toggleHotkey NOTIFY configChanged)
    Q_PROPERTY(QString openHotkey READ openHotkey NOTIFY configChanged)
    Q_PROPERTY(QString openHotkeyDisplay READ openHotkeyDisplay NOTIFY configChanged)
    Q_PROPERTY(QString hotkeyWarning READ hotkeyWarning NOTIFY hotkeyWarningChanged)
    Q_PROPERTY(bool launchAtStartup READ launchAtStartup NOTIFY configChanged)
    Q_PROPERTY(bool traySupported READ traySupported CONSTANT)
    Q_PROPERTY(bool isWindows READ isWindows CONSTANT)

    Q_PROPERTY(QStringList openaiModels READ openaiModels NOTIFY modelProbeChanged)
    Q_PROPERTY(bool probingOpenaiModels READ probingOpenaiModels NOTIFY modelProbeChanged)
    Q_PROPERTY(QString openaiProbeStatus READ openaiProbeStatus NOTIFY modelProbeChanged)
    Q_PROPERTY(QString openaiModelPriceHint READ openaiModelPriceHint NOTIFY configChanged)
    Q_PROPERTY(QStringList geminiModels READ geminiModels NOTIFY modelProbeChanged)
    Q_PROPERTY(bool probingGeminiModels READ probingGeminiModels NOTIFY modelProbeChanged)
    Q_PROPERTY(QString geminiProbeStatus READ geminiProbeStatus NOTIFY modelProbeChanged)
    Q_PROPERTY(QString geminiModelPriceHint READ geminiModelPriceHint NOTIFY configChanged)

    Q_PROPERTY(QVariantList modes READ modes NOTIFY configChanged)
    Q_PROPERTY(QVariantList history READ history NOTIFY historyChanged)
    Q_PROPERTY(QVariantList modelUsage READ modelUsage NOTIFY usageChanged)
    Q_PROPERTY(qint64 totalTokensUsed READ totalTokensUsed NOTIFY usageChanged)
    Q_PROPERTY(qint64 totalInputTokens READ totalInputTokens NOTIFY usageChanged)
    Q_PROPERTY(qint64 totalOutputTokens READ totalOutputTokens NOTIFY usageChanged)
    Q_PROPERTY(qint64 totalRequests READ totalRequests NOTIFY usageChanged)
    Q_PROPERTY(QStringList vocabularyTerms READ vocabularyTerms NOTIFY configChanged)
    Q_PROPERTY(QVariantList replacements READ replacements NOTIFY configChanged)

    Q_PROPERTY(int selectedHistoryIndex READ selectedHistoryIndex WRITE setSelectedHistoryIndex NOTIFY selectedHistoryIndexChanged)
    Q_PROPERTY(QString shortcutHint READ shortcutHint NOTIFY configChanged)
    Q_PROPERTY(int historyCount READ historyCount NOTIFY historyChanged)
    Q_PROPERTY(int modeCount READ modeCount NOTIFY configChanged)

public:
    explicit Backend(const Store &store = Store(), const ToolPaths &tools = {}, QObject *parent = nullptr);
    ~Backend() override;

    bool startIpcServer();
    void setHoldEventLoop(bool hold) { m_pipeline.setHoldEventLoop(hold); }
    void prewarmGlow();

    bool recording() const { return m_recording; }
    bool busy() const { return m_busy; }
    QString statusPhase() const { return m_statusPhase; }
    QString statusDetail() const { return m_statusDetail; }
    QString errorMessage() const { return m_errorMessage; }
    int elapsedSeconds() const { return m_elapsedSeconds; }

    QString activeModeId() const { return m_config.activeModeId; }
    QString activeModeName() const;
    QString language() const { return m_config.language; }
    QString transcriptionBackend() const { return m_config.transcriptionBackend; }
    QString postProcessBackend() const { return m_config.postProcessBackend; }
    QString agyModel() const { return m_config.agyModel; }
    QString codexModel() const { return m_config.codexModel; }
    QString openaiApiKey() const { return m_config.openaiApiKey; }
    QString openaiModel() const { return m_config.openaiModel; }
    QString openaiBaseUrl() const { return m_config.openaiBaseUrl; }
    bool openaiKeyFromEnv() const;
    QString geminiApiKey() const { return m_config.geminiApiKey; }
    QString geminiModel() const { return m_config.geminiModel; }
    bool geminiKeyFromEnv() const;
    QString customSttCommand() const { return m_config.customSttCommand; }
    bool autoPaste() const { return m_config.autoPaste; }
    bool notifyOnEvents() const { return m_config.notifyOnEvents; }
    bool borderGlow() const { return m_config.borderGlow; }
    double glowIntensity() const { return m_config.glowIntensity; }
    double glowInset() const { return m_config.glowInset; }
    int glowTopMargin() const { return m_config.glowTopMargin; }
    int glowBottomMargin() const { return m_config.glowBottomMargin; }
    int maxGlowMargin() const { return AppConfig::maxGlowMargin; }
    double glowCornerRadius() const { return m_config.glowCornerRadius; }
    double glowBorderScale() const { return m_config.glowBorderScale; }
    double glowOrbitSpeed() const { return m_config.glowOrbitSpeed; }
    int glowFadeMs() const { return m_config.glowFadeMs; }
    bool glowPreviewActive() const { return m_glowPreviewActive; }
    QString glowPreviewPhase() const { return m_glowPreviewPhase; }
    QString pttKey() const { return m_config.pttKey; }
    QString pttKey2() const { return m_config.pttKey2; }
    QString toggleHotkey() const { return m_config.toggleHotkey; }
    QString openHotkey() const { return m_config.openHotkey; }
    QString openHotkeyDisplay() const { return Store::formatHotkeyDisplay(m_config.openHotkey, true); }
    QString hotkeyWarning() const { return m_hotkeyWarning; }
    void setHotkeyWarning(const QString &warning);
    bool launchAtStartup() const { return m_config.launchAtStartup; }
    bool traySupported() const {
#ifdef VOX_HAS_TRAY
        return true;
#else
        return false;
#endif
    }
    bool isWindows() const {
#ifdef Q_OS_WIN
        return true;
#else
        return false;
#endif
    }

    QStringList openaiModels() const { return m_openaiModels; }
    bool probingOpenaiModels() const { return m_probingOpenaiModels; }
    QString openaiProbeStatus() const { return m_openaiProbeStatus; }
    QString openaiModelPriceHint() const;
    QStringList geminiModels() const { return m_geminiModels; }
    bool probingGeminiModels() const { return m_probingGeminiModels; }
    QString geminiProbeStatus() const { return m_geminiProbeStatus; }
    QString geminiModelPriceHint() const;

    QVariantList modes() const;
    QVariantList history() const;
    QVariantList modelUsage() const;
    qint64 totalTokensUsed() const;
    qint64 totalInputTokens() const;
    qint64 totalOutputTokens() const;
    qint64 totalRequests() const;
    QStringList vocabularyTerms() const { return m_config.vocabularyTerms; }
    QVariantList replacements() const;

    int selectedHistoryIndex() const { return m_selectedHistoryIndex; }
    QString shortcutHint() const;
    int historyCount() const { return static_cast<int>(m_history.size()); }
    int modeCount() const { return static_cast<int>(m_config.modes.size()); }

    Q_INVOKABLE void toggleRecording();
    Q_INVOKABLE void cancelOperation();
    Q_INVOKABLE void clearError();
    void handleHotkeyCommand(const QString &command) { handleIpcCommand(command); }

    Q_INVOKABLE void selectMode(const QString &id);
    Q_INVOKABLE QString saveMode(const QString &id, const QString &name, const QString &prompt);
    Q_INVOKABLE void deleteMode(const QString &id);
    Q_INVOKABLE void resetDefaultModes();

    Q_INVOKABLE void setLanguage(const QString &language);
    Q_INVOKABLE void setTranscriptionBackend(const QString &backend);
    Q_INVOKABLE void setPostProcessBackend(const QString &backend);
    Q_INVOKABLE void setAgyModel(const QString &model);
    Q_INVOKABLE void setCodexModel(const QString &model);
    Q_INVOKABLE void setOpenaiApiKey(const QString &key);
    Q_INVOKABLE void setOpenaiModel(const QString &model);
    Q_INVOKABLE void setOpenaiBaseUrl(const QString &url);
    Q_INVOKABLE void setGeminiApiKey(const QString &key);
    Q_INVOKABLE void setGeminiModel(const QString &model);
    Q_INVOKABLE void setCustomSttCommand(const QString &command);
    Q_INVOKABLE void setAutoPaste(bool enabled);
    Q_INVOKABLE void setNotifyOnEvents(bool enabled);
    Q_INVOKABLE void setBorderGlow(bool enabled);
    Q_INVOKABLE void setGlowIntensity(double intensity);
    Q_INVOKABLE void setGlowInset(double inset);
    Q_INVOKABLE void setGlowMargins(int top, int bottom);
    Q_INVOKABLE void setGlowCornerRadius(double radius);
    Q_INVOKABLE void setGlowBorderScale(double scale);
    Q_INVOKABLE void setGlowOrbitSpeed(double speed);
    Q_INVOKABLE void setGlowFadeMs(int fadeMs);
    Q_INVOKABLE void resetGlowDefaults();
    Q_INVOKABLE void setGlowPreviewActive(bool active);
    Q_INVOKABLE void setGlowPreviewPhase(const QString &phase);
    Q_INVOKABLE void pushGlowPreviewLive(double intensity, double inset, int topMargin, int bottomMargin,
                                           double cornerRadius, double borderScale, double orbitSpeed, int fadeMs);
    Q_INVOKABLE void setPttKey(const QString &key);
    Q_INVOKABLE void setPttKey2(const QString &key);
    Q_INVOKABLE void setToggleHotkey(const QString &combo);
    Q_INVOKABLE void setOpenHotkey(const QString &combo);
    Q_INVOKABLE void setLaunchAtStartup(bool enabled);
    Q_INVOKABLE void probeOpenaiModels(const QString &apiKeyInput = {}, const QString &baseUrlInput = {});
    Q_INVOKABLE void probeGeminiModels(const QString &apiKeyInput = {});

    Q_INVOKABLE void addVocabularyTerm(const QString &term);
    Q_INVOKABLE void removeVocabularyTerm(const QString &term);
    Q_INVOKABLE void addReplacement(const QString &from, const QString &to, bool caseSensitive);
    Q_INVOKABLE void removeReplacement(int index);

    Q_INVOKABLE void setSelectedHistoryIndex(int index);
    Q_INVOKABLE void copyHistoryText(int index, bool useRaw = false);
    Q_INVOKABLE void rerunHistory(int index, const QString &modeId = {}, const QString &backendOverride = {});
    Q_INVOKABLE void deleteHistory(int index);
    Q_INVOKABLE void clearHistory();
    Q_INVOKABLE void resetUsage();
    Q_INVOKABLE void processTestText(const QString &text, const QString &modeId = {},
                                     const QString &backendOverride = {});

signals:
    void statusChanged();
    void elapsedSecondsChanged();
    void configChanged();
    void historyChanged();
    void usageChanged();
    void selectedHistoryIndexChanged();
    void glowPreviewChanged();
    void modelProbeChanged();
    void raiseRequested();
    void notificationRequested(const QString &title, const QString &body, int timeoutMs);
    void hotkeyWarningChanged();

private:
    void persistConfig();
    void persistHistory();
    void armWatchers();
    void reloadFromDisk();
    void setStatus(bool recording, bool busy, const QString &phase, const QString &detail = {},
                   const QString &error = {});
    void handlePipelineFinished(const PipelineResult &result);
    void handleIpcCommand(const QString &command);

    Store m_store;
    Pipeline m_pipeline;
    AppConfig m_config;
    QList<HistoryEntry> m_history;
    QList<ModelUsageStats> m_usage;

    bool m_recording = false;
    bool m_busy = false;
    QString m_statusPhase = QStringLiteral("idle");
    QString m_statusDetail;
    QString m_errorMessage;
    int m_elapsedSeconds = 0;
    qint64 m_recordingStartedMs = 0;
    bool m_waitingForSilence = false;
    int m_silentStreakMs = 0;
    int m_selectedHistoryIndex = 0;
    QString m_activeWavPath;
    bool m_lastRunWasPaste = false;

    QTimer m_elapsedTimer;
    QTimer m_silenceWatchTimer;
    QTimer m_watchDebounce;
    QFileSystemWatcher m_watcher;
    QLocalServer m_ipcServer;
    QByteArray m_lastConfigBytes;
    qint64 m_lastOwnWriteMs = 0;

    bool m_glowPreviewActive = false;
    QString m_glowPreviewPhase = QStringLiteral("listening");
    bool m_glowListeningSent = false;
    QString m_hotkeyWarning;

    QNetworkAccessManager m_probeNam;
    QStringList m_openaiModels;
    bool m_probingOpenaiModels = false;
    QString m_openaiProbeStatus;
    QStringList m_geminiModels;
    bool m_probingGeminiModels = false;
    QString m_geminiProbeStatus;
};
