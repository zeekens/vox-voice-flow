#include "store.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <algorithm>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QUuid>

#ifdef Q_OS_WIN
#include <windows.h>
#include <wincrypt.h>
#else
#include <unistd.h>
#endif

namespace {

constexpr int kMaxHistoryEntries = 500;

QString resolveConfigDir(const QString &overrideDir) {
    if (!overrideDir.isEmpty())
        return overrideDir;
    const QString env = qEnvironmentVariable("VOX_CONFIG_DIR");
    if (!env.isEmpty())
        return env;
#ifdef Q_OS_WIN
    QString base = qEnvironmentVariable("APPDATA");
    if (base.isEmpty())
        base = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    if (base.isEmpty())
        base = QDir::homePath() + QStringLiteral("/AppData/Roaming");
    return base + QStringLiteral("/vox");
#else
    QString base = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    if (base.isEmpty())
        base = QDir::homePath() + QStringLiteral("/.config");
    return base + QStringLiteral("/vox");
#endif
}

QString resolveDataDir(const QString &overrideDir) {
    if (!overrideDir.isEmpty())
        return overrideDir;
    const QString env = qEnvironmentVariable("VOX_DATA_DIR");
    if (!env.isEmpty())
        return env;
#ifdef Q_OS_WIN
    QString base = qEnvironmentVariable("LOCALAPPDATA");
    if (base.isEmpty())
        base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (base.isEmpty())
        base = QDir::homePath() + QStringLiteral("/AppData/Local");
    return base + QStringLiteral("/vox");
#else
    QString base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (base.isEmpty())
        base = QDir::homePath() + QStringLiteral("/.local/share");
    return base + QStringLiteral("/vox");
#endif
}

QString resolveRuntimeDir(const QString &overrideDir) {
    if (!overrideDir.isEmpty())
        return overrideDir;
    const QString env = qEnvironmentVariable("VOX_RUNTIME_DIR");
    if (!env.isEmpty())
        return env;
#ifdef Q_OS_WIN
    QString user = qEnvironmentVariable("USERNAME").trimmed();
    user.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9._-]")), QStringLiteral("_"));
    if (user.isEmpty())
        user = QStringLiteral("user");
    const QString base = QDir::tempPath() + QStringLiteral("/vox-") + user;
    QDir().mkpath(base);
    return base;
#else
    QString base = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
    if (base.isEmpty()) {
        base = QDir::tempPath() + QStringLiteral("/vox-") + QString::number(::getuid());
        QDir().mkpath(base);
        QFile::setPermissions(base, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
    }
    return base;
#endif
}

#ifdef Q_OS_WIN
QString runtimePipeSuffix(const QString &runtimeDir) {
    const QByteArray normalized = QDir::cleanPath(runtimeDir).toLower().toUtf8();
    return QString::fromLatin1(QCryptographicHash::hash(normalized, QCryptographicHash::Sha256).toHex().left(8));
}

QString protectSecret(const QString &plain) {
    const QString trimmed = plain.trimmed();
    if (trimmed.isEmpty())
        return {};
    if (trimmed.startsWith(QLatin1String("dpapi:")))
        return trimmed;
    const QByteArray utf8 = trimmed.toUtf8();
    DATA_BLOB inBlob{static_cast<DWORD>(utf8.size()), reinterpret_cast<BYTE *>(const_cast<char *>(utf8.data()))};
    DATA_BLOB outBlob{};
    if (!CryptProtectData(&inBlob, L"VoxApiKey", nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &outBlob))
        return trimmed;
    const QByteArray cipher(reinterpret_cast<const char *>(outBlob.pbData), static_cast<qsizetype>(outBlob.cbData));
    LocalFree(outBlob.pbData);
    return QStringLiteral("dpapi:") + QString::fromLatin1(cipher.toBase64());
}

QString unprotectSecret(const QString &stored) {
    const QString trimmed = stored.trimmed();
    if (!trimmed.startsWith(QLatin1String("dpapi:")))
        return trimmed;
    const QByteArray cipher = QByteArray::fromBase64(trimmed.mid(6).toLatin1());
    if (cipher.isEmpty())
        return {};
    DATA_BLOB inBlob{static_cast<DWORD>(cipher.size()), reinterpret_cast<BYTE *>(const_cast<char *>(cipher.data()))};
    DATA_BLOB outBlob{};
    if (!CryptUnprotectData(&inBlob, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &outBlob))
        return {};
    const QString plain = QString::fromUtf8(reinterpret_cast<const char *>(outBlob.pbData),
                                            static_cast<qsizetype>(outBlob.cbData)).trimmed();
    LocalFree(outBlob.pbData);
    return plain;
}
#else
QString protectSecret(const QString &plain) { return plain.trimmed(); }
QString unprotectSecret(const QString &stored) { return stored.trimmed(); }
#endif

QString sanitizeBackend(const QString &value, const QStringList &allowed, const QString &fallback) {
    return allowed.contains(value) ? value : fallback;
}

} // namespace

Store::Store(const QString &configDir, const QString &dataDir, const QString &runtimeDir)
    : m_configDir(resolveConfigDir(configDir)),
      m_dataDir(resolveDataDir(dataDir)),
      m_runtimeDir(resolveRuntimeDir(runtimeDir)) {}

QString Store::socketPath() const {
#ifdef Q_OS_WIN
    return QStringLiteral("vox-ipc-") + runtimePipeSuffix(m_runtimeDir);
#else
    return m_runtimeDir + QStringLiteral("/vox.sock");
#endif
}

QString Store::workerSocketPath() const {
#ifdef Q_OS_WIN
    return QStringLiteral("vox-agy-") + runtimePipeSuffix(m_runtimeDir);
#else
    return m_runtimeDir + QStringLiteral("/vox-agy.sock");
#endif
}

QString Store::glowSocketPath() const {
#ifdef Q_OS_WIN
    return QStringLiteral("vox-glow-") + runtimePipeSuffix(m_runtimeDir);
#else
    return m_runtimeDir + QStringLiteral("/vox-glow.sock");
#endif
}

const QStringList &Store::allowedPttKeys() {
    static const QStringList keys{
        QStringLiteral("rwin"),  QStringLiteral("apps"),   QStringLiteral("rctrl"), QStringLiteral("ralt"),
        QStringLiteral("capslock"), QStringLiteral("mouse4"), QStringLiteral("mouse5"), QStringLiteral("mouse3"),
        QStringLiteral("f13"),   QStringLiteral("f14"),    QStringLiteral("f15"),   QStringLiteral("f16"),
        QStringLiteral("f17"),   QStringLiteral("f18"),    QStringLiteral("f19"),   QStringLiteral("f20"),
        QStringLiteral("f21"),   QStringLiteral("f22"),    QStringLiteral("f23"),   QStringLiteral("f24"),
        QStringLiteral("none"),
    };
    return keys;
}

QString Store::normalizeHotkeyCombo(const QString &combo, const QString &fallback, bool allowMouse) {
    const QString raw = combo.trimmed().toLower();
    if (raw.isEmpty())
        return fallback;
    if (raw == QLatin1String("none") || raw == QLatin1String("disabled"))
        return QStringLiteral("none");
    if (allowMouse
        && (raw == QLatin1String("mouse3") || raw == QLatin1String("mouse4") || raw == QLatin1String("mouse5"))) {
        return raw;
    }

    const QStringList parts = raw.split(QLatin1Char('+'), Qt::SkipEmptyParts);
    bool hasCtrl = false;
    bool hasAlt = false;
    bool hasShift = false;
    bool hasWin = false;
    QString keyPart;

    for (const QString &rawPart : parts) {
        const QString p = rawPart.trimmed();
        if (p.isEmpty())
            continue;
        if (p == QLatin1String("ctrl") || p == QLatin1String("control")) {
            hasCtrl = true;
        } else if (p == QLatin1String("alt")) {
            hasAlt = true;
        } else if (p == QLatin1String("shift")) {
            hasShift = true;
        } else if (p == QLatin1String("win") || p == QLatin1String("super") || p == QLatin1String("meta")) {
            hasWin = true;
        } else if (keyPart.isEmpty()) {
            keyPart = p;
        } else {
            return fallback;
        }
    }

    if (!(hasCtrl || hasAlt || hasShift || hasWin) || keyPart.isEmpty())
        return fallback;

    bool validKey = (keyPart == QLatin1String("space"));
    if (!validKey && keyPart.size() == 1) {
        const QChar c = keyPart.at(0);
        validKey = (c >= QLatin1Char('a') && c <= QLatin1Char('z'))
                   || (c >= QLatin1Char('0') && c <= QLatin1Char('9'));
    }
    if (!validKey && keyPart.startsWith(QLatin1Char('f'))) {
        bool ok = false;
        const int num = keyPart.mid(1).toInt(&ok);
        validKey = ok && num >= 1 && num <= 24;
    }
    if (!validKey)
        return fallback;

    QStringList canonical;
    if (hasCtrl)
        canonical << QStringLiteral("ctrl");
    if (hasWin)
        canonical << QStringLiteral("win");
    if (hasAlt)
        canonical << QStringLiteral("alt");
    if (hasShift)
        canonical << QStringLiteral("shift");
    canonical << keyPart;
    return canonical.join(QLatin1Char('+'));
}

QString Store::formatHotkeyDisplay(const QString &combo, bool windowsStyle) {
    const QString norm = normalizeHotkeyCombo(combo, QString(), true);
    if (norm.isEmpty() || norm == QLatin1String("none"))
        return QStringLiteral("Disabled");
    if (norm == QLatin1String("mouse3"))
        return QStringLiteral("Mouse 3 (Middle)");
    if (norm == QLatin1String("mouse4"))
        return QStringLiteral("Mouse 4 (Back)");
    if (norm == QLatin1String("mouse5"))
        return QStringLiteral("Mouse 5 (Forward)");

    QStringList out;
    for (const QString &part : norm.split(QLatin1Char('+'), Qt::SkipEmptyParts)) {
        if (part == QLatin1String("ctrl"))
            out << QStringLiteral("Ctrl");
        else if (part == QLatin1String("alt"))
            out << QStringLiteral("Alt");
        else if (part == QLatin1String("shift"))
            out << QStringLiteral("Shift");
        else if (part == QLatin1String("win"))
            out << (windowsStyle ? QStringLiteral("Win") : QStringLiteral("Super"));
        else if (part == QLatin1String("space"))
            out << QStringLiteral("Space");
        else
            out << part.toUpper();
    }
    return out.join(QLatin1Char('+'));
}

QList<Mode> Store::defaultModes() {
    return {
        {QStringLiteral("clean"),
         QStringLiteral("Clean Dictation"),
         QStringLiteral("Fix punctuation, capitalization, and filler words while preserving the speaker's exact "
                        "meaning and spoken language (English or Swedish)."),
         true},
        {QStringLiteral("code-prompt"),
         QStringLiteral("Code Prompt"),
         QStringLiteral("Turn the spoken dictation into a concise, clear prompt for a coding agent. Preserve "
                        "technical terms, symbols, filenames, and CLI commands accurately."),
         true},
        {QStringLiteral("casual"),
         QStringLiteral("Casual Message"),
         QStringLiteral("Rewrite into a natural, concise chat message while keeping the speaker's language and "
                        "intent."),
         true},
        {QStringLiteral("formal"),
         QStringLiteral("Formal Email"),
         QStringLiteral("Rewrite into clear, polite, well-structured professional prose suitable for an email "
                        "or document."),
         true},
        {QStringLiteral("translate-en"),
         QStringLiteral("Translate to English"),
         QStringLiteral("Transcribe the speech (whether Swedish or English) and output natural, polished English."),
         true},
        {QStringLiteral("translate-sv"),
         QStringLiteral("Translate to Swedish"),
         QStringLiteral("Transcribe the speech (whether English or Swedish) and output natural, polished Swedish "
                        "with accurate å/ä/ö spelling."),
         true},
        {QStringLiteral("verbatim"),
         QStringLiteral("Raw Verbatim"),
         QStringLiteral("Transcribe faithfully word-for-word with minimal editing."),
         true},
    };
}

AppConfig Store::defaultConfig() {
    AppConfig config;
    config.modes = defaultModes();
    config.vocabularyTerms = {
        QStringLiteral("Omarchy"),
        QStringLiteral("Superwhisper"),
        QStringLiteral("Antigravity"),
        QStringLiteral("Hyprland"),
        QStringLiteral("Codex"),
    };
    config.replacements = {
        {QStringLiteral("super whisper"), QStringLiteral("Superwhisper"), false},
        {QStringLiteral("anti-gravity"), QStringLiteral("Antigravity"), false},
    };
    return config;
}

Mode Store::findMode(const AppConfig &config, const QString &modeId) {
    for (const Mode &mode : config.modes) {
        if (mode.id == modeId)
            return mode;
    }
    if (!config.modes.isEmpty())
        return config.modes.first();
    return defaultModes().first();
}

QString Store::slugifyModeId(const QString &name) {
    QString slug = name.trimmed().toLower();
    slug.replace(QRegularExpression(QStringLiteral("[^a-z0-9]+")), QStringLiteral("-"));
    slug.remove(QRegularExpression(QStringLiteral("^-+|-+$")));
    if (slug.isEmpty())
        slug = QStringLiteral("mode-") + QUuid::createUuid().toString(QUuid::Id128).left(8);
    return slug;
}

AppConfig Store::loadConfig() const {
    AppConfig config = defaultConfig();
    QFile file(configPath());
    if (!file.open(QIODevice::ReadOnly))
        return config;

    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject())
        return config;

    const QJsonObject obj = doc.object();
    config.transcriptionBackend = sanitizeBackend(
        obj.value(QStringLiteral("transcriptionBackend")).toString(config.transcriptionBackend),
        {QStringLiteral("gemini"), QStringLiteral("openai"), QStringLiteral("agy"), QStringLiteral("superwhisper"),
         QStringLiteral("custom")},
        QStringLiteral("agy"));
    config.postProcessBackend = sanitizeBackend(
        obj.value(QStringLiteral("postProcessBackend")).toString(config.postProcessBackend),
        {QStringLiteral("none"), QStringLiteral("gemini"), QStringLiteral("agy"), QStringLiteral("codex")},
        QStringLiteral("none"));
    if (obj.contains(QStringLiteral("agyModel")))
        config.agyModel = obj.value(QStringLiteral("agyModel")).toString().trimmed();
    if (obj.contains(QStringLiteral("codexModel")))
        config.codexModel = obj.value(QStringLiteral("codexModel")).toString().trimmed();
    if (obj.contains(QStringLiteral("openaiApiKey")))
        config.openaiApiKey = unprotectSecret(obj.value(QStringLiteral("openaiApiKey")).toString());
    if (obj.contains(QStringLiteral("openaiModel"))) {
        const QString m = obj.value(QStringLiteral("openaiModel")).toString().trimmed();
        if (!m.isEmpty())
            config.openaiModel = m;
    }
    if (obj.contains(QStringLiteral("openaiBaseUrl"))) {
        const QString u = obj.value(QStringLiteral("openaiBaseUrl")).toString().trimmed();
        if (!u.isEmpty())
            config.openaiBaseUrl = u;
    }
    if (obj.contains(QStringLiteral("geminiApiKey")))
        config.geminiApiKey = unprotectSecret(obj.value(QStringLiteral("geminiApiKey")).toString());
    if (obj.contains(QStringLiteral("geminiModel"))) {
        const QString m = obj.value(QStringLiteral("geminiModel")).toString().trimmed();
        if (!m.isEmpty())
            config.geminiModel = m;
    }
    if (obj.contains(QStringLiteral("customSttCommand")))
        config.customSttCommand = obj.value(QStringLiteral("customSttCommand")).toString();
    config.language = sanitizeBackend(
        obj.value(QStringLiteral("language")).toString(config.language),
        {QStringLiteral("auto"), QStringLiteral("en"), QStringLiteral("sv")},
        QStringLiteral("auto"));
    if (obj.contains(QStringLiteral("activeModeId")))
        config.activeModeId = obj.value(QStringLiteral("activeModeId")).toString(config.activeModeId);
    if (obj.contains(QStringLiteral("autoPaste")))
        config.autoPaste = obj.value(QStringLiteral("autoPaste")).toBool(true);
    if (obj.contains(QStringLiteral("notifyOnEvents")))
        config.notifyOnEvents = obj.value(QStringLiteral("notifyOnEvents")).toBool(true);
    if (obj.contains(QStringLiteral("borderGlow")))
        config.borderGlow = obj.value(QStringLiteral("borderGlow")).toBool(true);
    if (obj.contains(QStringLiteral("glowIntensity")))
        config.glowIntensity = qBound(0.10, obj.value(QStringLiteral("glowIntensity")).toDouble(0.75), 1.00);
    if (obj.contains(QStringLiteral("glowInset")))
        config.glowInset = qBound(0.0, obj.value(QStringLiteral("glowInset")).toDouble(12.0), 40.0);
    if (obj.contains(QStringLiteral("glowCornerRadius")))
        config.glowCornerRadius = qBound(0.0, obj.value(QStringLiteral("glowCornerRadius")).toDouble(42.0), 120.0);
    if (obj.contains(QStringLiteral("glowBorderScale")))
        config.glowBorderScale = qBound(0.30, obj.value(QStringLiteral("glowBorderScale")).toDouble(0.60), 1.30);
    if (obj.contains(QStringLiteral("glowOrbitSpeed")))
        config.glowOrbitSpeed = qBound(0.05, obj.value(QStringLiteral("glowOrbitSpeed")).toDouble(0.30), 1.50);
    if (obj.contains(QStringLiteral("glowFadeMs")))
        config.glowFadeMs = qBound(200, obj.value(QStringLiteral("glowFadeMs")).toInt(1000), 2500);
    if (obj.contains(QStringLiteral("pttKey"))) {
        config.pttKey = sanitizeBackend(
            obj.value(QStringLiteral("pttKey")).toString(config.pttKey).trimmed().toLower(),
            allowedPttKeys(),
            QStringLiteral("rwin"));
    }
    if (obj.contains(QStringLiteral("pttKey2"))) {
        config.pttKey2 = sanitizeBackend(
            obj.value(QStringLiteral("pttKey2")).toString(config.pttKey2).trimmed().toLower(),
            allowedPttKeys(),
            QStringLiteral("none"));
    }
    if (obj.contains(QStringLiteral("toggleHotkey"))) {
        config.toggleHotkey = normalizeHotkeyCombo(
            obj.value(QStringLiteral("toggleHotkey")).toString(config.toggleHotkey),
            QStringLiteral("ctrl+alt+space"),
            true);
    }
    if (obj.contains(QStringLiteral("openHotkey"))) {
        config.openHotkey = normalizeHotkeyCombo(
            obj.value(QStringLiteral("openHotkey")).toString(config.openHotkey),
            QStringLiteral("win+alt+v"));
    }
    if (obj.contains(QStringLiteral("launchAtStartup")))
        config.launchAtStartup = obj.value(QStringLiteral("launchAtStartup")).toBool(false);

    if (obj.value(QStringLiteral("modes")).isArray()) {
        QList<Mode> loadedModes;
        for (const QJsonValue &val : obj.value(QStringLiteral("modes")).toArray()) {
            const QJsonObject mObj = val.toObject();
            const QString id = mObj.value(QStringLiteral("id")).toString().trimmed();
            const QString name = mObj.value(QStringLiteral("name")).toString().trimmed();
            const QString prompt = mObj.value(QStringLiteral("prompt")).toString();
            if (!id.isEmpty() && !name.isEmpty())
                loadedModes.append({id, name, prompt, mObj.value(QStringLiteral("builtin")).toBool(false)});
        }
        if (!loadedModes.isEmpty())
            config.modes = loadedModes;
    }

    if (obj.value(QStringLiteral("vocabularyTerms")).isArray()) {
        config.vocabularyTerms.clear();
        for (const QJsonValue &val : obj.value(QStringLiteral("vocabularyTerms")).toArray()) {
            const QString term = val.toString().trimmed();
            if (!term.isEmpty() && !config.vocabularyTerms.contains(term))
                config.vocabularyTerms.append(term);
        }
    }

    if (obj.value(QStringLiteral("replacements")).isArray()) {
        config.replacements.clear();
        for (const QJsonValue &val : obj.value(QStringLiteral("replacements")).toArray()) {
            const QJsonObject rObj = val.toObject();
            const QString from = rObj.value(QStringLiteral("from")).toString();
            const QString to = rObj.value(QStringLiteral("to")).toString();
            if (!from.isEmpty())
                config.replacements.append({from, to, rObj.value(QStringLiteral("caseSensitive")).toBool(false)});
        }
    }

    bool activeFound = false;
    for (const Mode &mode : config.modes) {
        if (mode.id == config.activeModeId) {
            activeFound = true;
            break;
        }
    }
    if (!activeFound && !config.modes.isEmpty())
        config.activeModeId = config.modes.first().id;

    return config;
}

bool Store::saveConfig(const AppConfig &config, QString *error) const {
    QJsonObject obj;
    obj.insert(QStringLiteral("transcriptionBackend"), config.transcriptionBackend);
    obj.insert(QStringLiteral("postProcessBackend"), config.postProcessBackend);
    obj.insert(QStringLiteral("agyModel"), config.agyModel);
    obj.insert(QStringLiteral("codexModel"), config.codexModel);
    obj.insert(QStringLiteral("openaiApiKey"), protectSecret(config.openaiApiKey));
    obj.insert(QStringLiteral("openaiModel"), config.openaiModel);
    obj.insert(QStringLiteral("openaiBaseUrl"), config.openaiBaseUrl);
    obj.insert(QStringLiteral("geminiApiKey"), protectSecret(config.geminiApiKey));
    obj.insert(QStringLiteral("geminiModel"), config.geminiModel);
    obj.insert(QStringLiteral("customSttCommand"), config.customSttCommand);
    obj.insert(QStringLiteral("language"), config.language);
    obj.insert(QStringLiteral("activeModeId"), config.activeModeId);
    obj.insert(QStringLiteral("autoPaste"), config.autoPaste);
    obj.insert(QStringLiteral("notifyOnEvents"), config.notifyOnEvents);
    obj.insert(QStringLiteral("borderGlow"), config.borderGlow);
    obj.insert(QStringLiteral("glowIntensity"), qBound(0.10, config.glowIntensity, 1.00));
    obj.insert(QStringLiteral("glowInset"), qBound(0.0, config.glowInset, 40.0));
    obj.insert(QStringLiteral("glowCornerRadius"), qBound(0.0, config.glowCornerRadius, 120.0));
    obj.insert(QStringLiteral("glowBorderScale"), qBound(0.30, config.glowBorderScale, 1.30));
    obj.insert(QStringLiteral("glowOrbitSpeed"), qBound(0.05, config.glowOrbitSpeed, 1.50));
    obj.insert(QStringLiteral("glowFadeMs"), qBound(200, config.glowFadeMs, 2500));
    obj.insert(QStringLiteral("pttKey"), config.pttKey);
    obj.insert(QStringLiteral("pttKey2"), config.pttKey2);
    obj.insert(QStringLiteral("toggleHotkey"), config.toggleHotkey);
    obj.insert(QStringLiteral("openHotkey"), config.openHotkey);
    obj.insert(QStringLiteral("launchAtStartup"), config.launchAtStartup);

    QJsonArray modesArray;
    for (const Mode &mode : config.modes) {
        QJsonObject mObj;
        mObj.insert(QStringLiteral("id"), mode.id);
        mObj.insert(QStringLiteral("name"), mode.name);
        mObj.insert(QStringLiteral("prompt"), mode.prompt);
        mObj.insert(QStringLiteral("builtin"), mode.builtin);
        modesArray.append(mObj);
    }
    obj.insert(QStringLiteral("modes"), modesArray);

    QJsonArray termsArray;
    for (const QString &term : config.vocabularyTerms)
        termsArray.append(term);
    obj.insert(QStringLiteral("vocabularyTerms"), termsArray);

    QJsonArray replacementsArray;
    for (const ReplacementRule &rule : config.replacements) {
        QJsonObject rObj;
        rObj.insert(QStringLiteral("from"), rule.from);
        rObj.insert(QStringLiteral("to"), rule.to);
        rObj.insert(QStringLiteral("caseSensitive"), rule.caseSensitive);
        replacementsArray.append(rObj);
    }
    obj.insert(QStringLiteral("replacements"), replacementsArray);

    const bool hasKey = !config.openaiApiKey.trimmed().isEmpty()
                        || !config.geminiApiKey.trimmed().isEmpty();
    return writeJsonAtomic(configPath(), QJsonDocument(obj).toJson(QJsonDocument::Indented), error, hasKey);
}

QList<HistoryEntry> Store::loadHistory() const {
    QList<HistoryEntry> entries;
    QFile file(historyPath());
    if (!file.open(QIODevice::ReadOnly))
        return entries;

    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isArray())
        return entries;

    for (const QJsonValue &val : doc.array()) {
        const QJsonObject obj = val.toObject();
        HistoryEntry entry;
        entry.id = obj.value(QStringLiteral("id")).toString();
        entry.timestamp = obj.value(QStringLiteral("timestamp")).toString();
        entry.durationMs = obj.value(QStringLiteral("durationMs")).toInt();
        entry.modeId = obj.value(QStringLiteral("modeId")).toString();
        entry.modeName = obj.value(QStringLiteral("modeName")).toString();
        entry.language = obj.value(QStringLiteral("language")).toString();
        entry.transcriptionBackend = obj.value(QStringLiteral("transcriptionBackend")).toString();
        entry.postProcessBackend = obj.value(QStringLiteral("postProcessBackend")).toString();
        entry.rawText = obj.value(QStringLiteral("rawText")).toString();
        entry.finalText = obj.value(QStringLiteral("finalText")).toString();
        entry.error = obj.value(QStringLiteral("error")).toString();
        const QJsonArray usagesArr = obj.value(QStringLiteral("usages")).toArray();
        for (const QJsonValue &uVal : usagesArr) {
            const QJsonObject uObj = uVal.toObject();
            TokenUsage usage;
            usage.backend = uObj.value(QStringLiteral("backend")).toString();
            usage.model = uObj.value(QStringLiteral("model")).toString();
            usage.inputTokens = uObj.value(QStringLiteral("inputTokens")).toInteger();
            usage.audioInputTokens = uObj.value(QStringLiteral("audioInputTokens")).toInteger();
            usage.textInputTokens = uObj.value(QStringLiteral("textInputTokens")).toInteger();
            usage.outputTokens = uObj.value(QStringLiteral("outputTokens")).toInteger();
            usage.totalTokens = uObj.value(QStringLiteral("totalTokens")).toInteger();
            usage.audioSeconds = uObj.value(QStringLiteral("audioSeconds")).toDouble();
            if (!usage.backend.isEmpty() || !usage.model.isEmpty() || usage.totalTokens > 0)
                entry.usages.append(usage);
        }
        entries.append(entry);
    }
    return entries;
}

bool Store::saveHistory(const QList<HistoryEntry> &entries, QString *error) const {
    QDir().mkpath(m_dataDir);
    QLockFile lock(m_dataDir + QStringLiteral("/vox-data.lock"));
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(3000)) {
        if (error)
            *error = QStringLiteral("Timed out locking Vox data directory.");
        return false;
    }
    return saveHistoryUnlocked(entries, error);
}

bool Store::saveHistoryUnlocked(const QList<HistoryEntry> &entries, QString *error) const {
    QJsonArray arr;
    const int limit = qMin<int>(entries.size(), kMaxHistoryEntries);
    for (int i = 0; i < limit; ++i) {
        const HistoryEntry &entry = entries[i];
        QJsonObject obj;
        obj.insert(QStringLiteral("id"), entry.id);
        obj.insert(QStringLiteral("timestamp"), entry.timestamp);
        obj.insert(QStringLiteral("durationMs"), entry.durationMs);
        obj.insert(QStringLiteral("modeId"), entry.modeId);
        obj.insert(QStringLiteral("modeName"), entry.modeName);
        obj.insert(QStringLiteral("language"), entry.language);
        obj.insert(QStringLiteral("transcriptionBackend"), entry.transcriptionBackend);
        obj.insert(QStringLiteral("postProcessBackend"), entry.postProcessBackend);
        obj.insert(QStringLiteral("rawText"), entry.rawText);
        obj.insert(QStringLiteral("finalText"), entry.finalText);
        obj.insert(QStringLiteral("error"), entry.error);
        if (!entry.usages.isEmpty()) {
            QJsonArray usagesArr;
            for (const TokenUsage &u : entry.usages) {
                QJsonObject uObj;
                uObj.insert(QStringLiteral("backend"), u.backend);
                uObj.insert(QStringLiteral("model"), u.model);
                uObj.insert(QStringLiteral("inputTokens"), u.inputTokens);
                uObj.insert(QStringLiteral("audioInputTokens"), u.audioInputTokens);
                uObj.insert(QStringLiteral("textInputTokens"), u.textInputTokens);
                uObj.insert(QStringLiteral("outputTokens"), u.outputTokens);
                uObj.insert(QStringLiteral("totalTokens"), u.totalTokens);
                uObj.insert(QStringLiteral("audioSeconds"), u.audioSeconds);
                usagesArr.append(uObj);
            }
            obj.insert(QStringLiteral("usages"), usagesArr);
        }
        arr.append(obj);
    }
    return writeJsonAtomic(historyPath(), QJsonDocument(arr).toJson(QJsonDocument::Indented), error);
}

bool Store::appendHistory(const HistoryEntry &entry, QString *error) const {
    QDir().mkpath(m_dataDir);
    QLockFile lock(m_dataDir + QStringLiteral("/vox-data.lock"));
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(3000)) {
        if (error)
            *error = QStringLiteral("Timed out locking Vox data directory.");
        return false;
    }
    QList<HistoryEntry> entries = loadHistory();
    entries.prepend(entry);
    while (entries.size() > kMaxHistoryEntries)
        entries.removeLast();
    return saveHistoryUnlocked(entries, error);
}

QList<ModelUsageStats> Store::loadUsage() const {
    QList<ModelUsageStats> stats;
    QFile file(usagePath());
    if (!file.open(QIODevice::ReadOnly))
        return stats;

    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isArray())
        return stats;

    for (const QJsonValue &val : doc.array()) {
        const QJsonObject obj = val.toObject();
        ModelUsageStats s;
        s.backend = obj.value(QStringLiteral("backend")).toString();
        s.model = obj.value(QStringLiteral("model")).toString();
        s.requests = obj.value(QStringLiteral("requests")).toInteger();
        s.inputTokens = obj.value(QStringLiteral("inputTokens")).toInteger();
        s.audioInputTokens = obj.value(QStringLiteral("audioInputTokens")).toInteger();
        s.textInputTokens = obj.value(QStringLiteral("textInputTokens")).toInteger();
        s.outputTokens = obj.value(QStringLiteral("outputTokens")).toInteger();
        s.totalTokens = obj.value(QStringLiteral("totalTokens")).toInteger();
        s.audioSeconds = obj.value(QStringLiteral("audioSeconds")).toDouble();
        s.lastUsed = obj.value(QStringLiteral("lastUsed")).toString();
        if (!s.model.isEmpty() || !s.backend.isEmpty())
            stats.append(s);
    }
    return stats;
}

bool Store::saveUsage(const QList<ModelUsageStats> &stats, QString *error) const {
    QDir().mkpath(m_dataDir);
    QLockFile lock(m_dataDir + QStringLiteral("/vox-data.lock"));
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(3000)) {
        if (error)
            *error = QStringLiteral("Timed out locking Vox data directory.");
        return false;
    }
    return saveUsageUnlocked(stats, error);
}

bool Store::saveUsageUnlocked(const QList<ModelUsageStats> &stats, QString *error) const {
    QList<ModelUsageStats> sorted = stats;
    std::sort(sorted.begin(), sorted.end(), [](const ModelUsageStats &a, const ModelUsageStats &b) {
        if (a.totalTokens != b.totalTokens)
            return a.totalTokens > b.totalTokens;
        if (a.requests != b.requests)
            return a.requests > b.requests;
        return a.model < b.model;
    });

    QJsonArray arr;
    for (const ModelUsageStats &s : sorted) {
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
    return writeJsonAtomic(usagePath(), QJsonDocument(arr).toJson(QJsonDocument::Indented), error);
}

bool Store::recordUsage(const QList<TokenUsage> &events, QString *error) const {
    if (events.isEmpty())
        return true;

    QDir().mkpath(m_dataDir);
    QLockFile lock(m_dataDir + QStringLiteral("/vox-data.lock"));
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(3000)) {
        if (error)
            *error = QStringLiteral("Timed out locking Vox data directory.");
        return false;
    }

    QList<ModelUsageStats> stats = loadUsage();
    const QString now = QDateTime::currentDateTime().toString(Qt::ISODate);

    for (const TokenUsage &ev : events) {
        const QString backend = ev.backend.trimmed();
        const QString model = ev.model.trimmed().isEmpty() ? backend : ev.model.trimmed();
        if (backend.isEmpty() && model.isEmpty())
            continue;

        const qint64 total = ev.totalTokens > 0 ? ev.totalTokens : (ev.inputTokens + ev.outputTokens);
        bool merged = false;
        for (ModelUsageStats &s : stats) {
            if (s.backend == backend && s.model == model) {
                ++s.requests;
                s.inputTokens += ev.inputTokens;
                s.audioInputTokens += ev.audioInputTokens;
                s.textInputTokens += ev.textInputTokens;
                s.outputTokens += ev.outputTokens;
                s.totalTokens += total;
                s.audioSeconds += ev.audioSeconds;
                s.lastUsed = now;
                merged = true;
                break;
            }
        }
        if (!merged) {
            ModelUsageStats created;
            created.backend = backend;
            created.model = model;
            created.requests = 1;
            created.inputTokens = ev.inputTokens;
            created.audioInputTokens = ev.audioInputTokens;
            created.textInputTokens = ev.textInputTokens;
            created.outputTokens = ev.outputTokens;
            created.totalTokens = total;
            created.audioSeconds = ev.audioSeconds;
            created.lastUsed = now;
            stats.append(created);
        }
    }

    return saveUsageUnlocked(stats, error);
}

bool Store::resetUsage(QString *error) const {
    return saveUsage({}, error);
}

QString Store::applyReplacements(const QString &text, const QList<ReplacementRule> &rules) {
    QString result = text;
    for (const ReplacementRule &rule : rules) {
        if (rule.from.isEmpty())
            continue;
        // Match whole words when the source starts/ends with word characters so
        // partial substrings aren't rewritten unexpectedly.
        const bool startWord = rule.from.front().isLetterOrNumber() || rule.from.front() == QLatin1Char('_');
        const bool endWord = rule.from.back().isLetterOrNumber() || rule.from.back() == QLatin1Char('_');
        QString pattern = QRegularExpression::escape(rule.from);
        if (startWord)
            pattern.prepend(QStringLiteral("\\b"));
        if (endWord)
            pattern.append(QStringLiteral("\\b"));
        QRegularExpression::PatternOptions opts = QRegularExpression::UseUnicodePropertiesOption;
        if (!rule.caseSensitive)
            opts |= QRegularExpression::CaseInsensitiveOption;
        QRegularExpression regex(pattern, opts);
        result.replace(regex, rule.to);
    }
    return result;
}

bool Store::writeJsonAtomic(const QString &path, const QByteArray &data, QString *error, bool ownerOnly) {
    const QFileInfo info(path);
    if (!QDir().mkpath(info.absolutePath())) {
        if (error)
            *error = QStringLiteral("Failed to create directory: ") + info.absolutePath();
        return false;
    }
#ifndef Q_OS_WIN
    if (ownerOnly)
        QFile::setPermissions(info.absolutePath(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
#endif
    QSaveFile file(path);
    file.setDirectWriteFallback(false);
    if (!file.open(QIODevice::WriteOnly)) {
        if (error)
            *error = file.errorString();
        return false;
    }
#ifndef Q_OS_WIN
    if (ownerOnly)
        file.setPermissions(QFile::ReadOwner | QFile::WriteOwner);
#endif
    if (file.write(data) != data.size()) {
        file.cancelWriting();
        if (error)
            *error = file.errorString();
        return false;
    }
    if (!file.commit()) {
        if (error)
            *error = file.errorString();
        return false;
    }
#ifndef Q_OS_WIN
    if (ownerOnly)
        QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner);
#else
    Q_UNUSED(ownerOnly);
#endif
    return true;
}
