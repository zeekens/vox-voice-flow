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
};

struct AppConfig {
    QString transcriptionBackend = QStringLiteral("agy");
    QString postProcessBackend = QStringLiteral("none");
    QString agyModel = QStringLiteral("gemini-4-hydrogen-low");
    QString codexModel;
    QString openaiApiKey;
    QString openaiModel = QStringLiteral("gpt-4o-mini-transcribe");
    QString openaiBaseUrl = QStringLiteral("https://api.openai.com/v1/audio/transcriptions");
    QString customSttCommand;
    QString language = QStringLiteral("auto");
    QString activeModeId = QStringLiteral("clean");
    bool autoPaste = true;
    bool notifyOnEvents = true;
    bool borderGlow = true;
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
    QString socketPath() const { return m_runtimeDir + QStringLiteral("/vox.sock"); }
    QString workerSocketPath() const { return m_runtimeDir + QStringLiteral("/vox-agy.sock"); }
    QString glowSocketPath() const { return m_runtimeDir + QStringLiteral("/vox-glow.sock"); }
    QString recordingStatePath() const { return m_runtimeDir + QStringLiteral("/vox-recording.json"); }

    AppConfig loadConfig() const;
    bool saveConfig(const AppConfig &config, QString *error = nullptr) const;

    QList<HistoryEntry> loadHistory() const;
    bool saveHistory(const QList<HistoryEntry> &entries, QString *error = nullptr) const;
    bool appendHistory(const HistoryEntry &entry, QString *error = nullptr) const;

    static QList<Mode> defaultModes();
    static AppConfig defaultConfig();
    static Mode findMode(const AppConfig &config, const QString &modeId);
    static QString applyReplacements(const QString &text, const QList<ReplacementRule> &rules);
    static QString slugifyModeId(const QString &name);

private:
    static bool writeJsonAtomic(const QString &path, const QByteArray &data, QString *error);

    QString m_configDir;
    QString m_dataDir;
    QString m_runtimeDir;
};
