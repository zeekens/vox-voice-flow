#pragma once

#include <QList>
#include <QString>
#include <QStringList>

struct Mode {
    QString id;
    QString name;
    QString prompt;
    bool builtin = false;
};

struct ReplacementRule {
    QString from;
    QString to;
    bool caseSensitive = false;
};

struct TokenUsage {
    QString backend;
    QString model;
    qint64 inputTokens = 0;
    qint64 audioInputTokens = 0;
    qint64 textInputTokens = 0;
    qint64 outputTokens = 0;
    qint64 totalTokens = 0;
    double audioSeconds = 0.0;
};

struct ModelUsageStats {
    QString backend;
    QString model;
    qint64 requests = 0;
    qint64 inputTokens = 0;
    qint64 audioInputTokens = 0;
    qint64 textInputTokens = 0;
    qint64 outputTokens = 0;
    qint64 totalTokens = 0;
    double audioSeconds = 0.0;
    QString lastUsed;
};

struct HistoryEntry {
    QString id;
    QString timestamp;
    int durationMs = 0;
    QString modeId;
    QString modeName;
    QString language;
    QString transcriptionBackend;
    QString postProcessBackend;
    QString rawText;
    QString finalText;
    QString error;
    QList<TokenUsage> usages;
};

struct AppConfig {
    QString transcriptionBackend = QStringLiteral("agy");
    QString postProcessBackend = QStringLiteral("none");
    QString agyModel = QStringLiteral("gemini-4-hydrogen-low");
    QString codexModel;
    QString openaiApiKey;
    QString openaiModel = QStringLiteral("gpt-4o-mini-transcribe");
    QString openaiBaseUrl = QStringLiteral("https://api.openai.com/v1/audio/transcriptions");
    QString geminiApiKey;
    QString geminiModel = QStringLiteral("gemini-2.5-flash");
    QString customSttCommand;
    QString language = QStringLiteral("auto");
    QString activeModeId = QStringLiteral("clean");
    bool autoPaste = true;
    bool notifyOnEvents = true;
    bool borderGlow = true;
    double glowIntensity = 0.75;
    double glowInset = 12.0;
    static constexpr int maxGlowMargin = 240;
    int glowTopMargin = 0;
    int glowBottomMargin = 0;
    double glowCornerRadius = 42.0;
    double glowBorderScale = 0.60;
    double glowOrbitSpeed = 0.30;
    int glowFadeMs = 1000;
    QString pttKey = QStringLiteral("rwin");
    QString pttKey2 = QStringLiteral("none");
    QString toggleHotkey = QStringLiteral("ctrl+alt+space");
    QString openHotkey = QStringLiteral("win+alt+v");
    bool launchAtStartup = false;
    QList<Mode> modes;
    QStringList vocabularyTerms;
    QList<ReplacementRule> replacements;
};

// Persistent JSON store for Vox configuration, modes, vocabulary, and history.
class Store {
public:
    explicit Store(const QString &configDir = {}, const QString &dataDir = {}, const QString &runtimeDir = {});

    QString configDir() const { return m_configDir; }
    QString dataDir() const { return m_dataDir; }
    QString runtimeDir() const { return m_runtimeDir; }
    QString configPath() const { return m_configDir + QStringLiteral("/config.json"); }
    QString historyPath() const { return m_dataDir + QStringLiteral("/history.json"); }
    QString usagePath() const { return m_dataDir + QStringLiteral("/usage.json"); }
    QString socketPath() const;
    QString workerSocketPath() const;
    QString glowSocketPath() const;
    QString ipcLockPath() const { return m_runtimeDir + QStringLiteral("/vox-ipc.lock"); }
    QString workerLockPath() const { return m_runtimeDir + QStringLiteral("/vox-agy.lock"); }
    QString glowLockPath() const { return m_runtimeDir + QStringLiteral("/vox-glow.lock"); }
    QString glowDesiredPath() const { return m_runtimeDir + QStringLiteral("/vox-glow.desired"); }
    QString recordingStatePath() const { return m_runtimeDir + QStringLiteral("/vox-recording.json"); }

    AppConfig loadConfig() const;
    bool saveConfig(const AppConfig &config, QString *error = nullptr) const;

    QList<HistoryEntry> loadHistory() const;
    bool saveHistory(const QList<HistoryEntry> &entries, QString *error = nullptr) const;
    bool appendHistory(const HistoryEntry &entry, QString *error = nullptr) const;

    QList<ModelUsageStats> loadUsage() const;
    bool saveUsage(const QList<ModelUsageStats> &stats, QString *error = nullptr) const;
    bool recordUsage(const QList<TokenUsage> &events, QString *error = nullptr) const;
    bool resetUsage(QString *error = nullptr) const;

    static QList<Mode> defaultModes();
    static AppConfig defaultConfig();
    static Mode findMode(const AppConfig &config, const QString &modeId);
    static QString applyReplacements(const QString &text, const QList<ReplacementRule> &rules);
    static QString slugifyModeId(const QString &name);
    static const QStringList &allowedPttKeys();
    static QString normalizeHotkeyCombo(const QString &combo, const QString &fallback);
    static QString formatHotkeyDisplay(const QString &combo, bool windowsStyle = true);

private:
    bool saveHistoryUnlocked(const QList<HistoryEntry> &entries, QString *error) const;
    bool saveUsageUnlocked(const QList<ModelUsageStats> &stats, QString *error) const;
    static bool writeJsonAtomic(const QString &path, const QByteArray &data, QString *error, bool ownerOnly = false);

    QString m_configDir;
    QString m_dataDir;
    QString m_runtimeDir;
};
