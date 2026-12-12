#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalServer>
#include <QLocalSocket>
#include <QProcess>
#include <QProcessEnvironment>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickView>
#include <QQuickWindow>
#include <QRegularExpression>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QVector4D>
#include <QtEndian>
#include <QtTest>
#include <cmath>

#include "agyworker.h"
#include "backend.h"
#include "glow.h"
#include "glowmeter.h"
#include "pipeline.h"
#include "store.h"
#include "stormitem.h"
#include "theme.h"
#include "translator.h"
#ifdef Q_OS_WIN
#include "winhotkeys.h"
#endif

#include <QUuid>

namespace {

bool write(const QString &path, const QByteArray &contents) {
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(contents) == contents.size();
}

bool writeExecutable(const QString &path, const QByteArray &contents) {
    if (!write(path, contents))
        return false;
    return QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
}

QString makeTestPipeName(const QTemporaryDir &dir, const QString &name) {
#ifdef Q_OS_WIN
    Q_UNUSED(dir);
    return QStringLiteral("vox-test-%1-%2").arg(name, QUuid::createUuid().toString(QUuid::Id128).left(8));
#else
    return dir.filePath(name);
#endif
}

QString writePythonTool(const QString &basePath, const QByteArray &pyBodyWithoutShebang) {
#ifdef Q_OS_WIN
    const QString pyPath = basePath + QStringLiteral(".py");
    const QString cmdPath = basePath + QStringLiteral(".cmd");
    if (!write(pyPath, "# -*- coding: utf-8 -*-\n" + pyBodyWithoutShebang))
        return {};
    const QByteArray cmd = "@echo off\r\npython -X utf8 \"%~dp0"
                           + QFileInfo(pyPath).fileName().toUtf8() + "\" %*\r\n";
    if (!write(cmdPath, cmd))
        return {};
    return cmdPath;
#else
    if (!writeExecutable(basePath, "#!/usr/bin/env python3\n" + pyBodyWithoutShebang))
        return {};
    return basePath;
#endif
}

int lines(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll().count('\n') : 0;
}

QByteArray fakeWavBytes() {
    // 44-byte RIFF header + 160 bytes (80 samples) of 440 Hz tone so wav size > 44 bytes and non-silent.
    QByteArray data("RIFF\x24\x01\x00\x00" "WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00"
                    "\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00" "data\xa0\x00\x00\x00",
                    44);
    for (int i = 0; i < 80; ++i) {
        const qint16 sample = static_cast<qint16>(2400.0 * std::sin(2.0 * 3.14159265358979323846 * 440.0 * i / 16000.0));
        char le[2];
        qToLittleEndian<qint16>(sample, reinterpret_cast<uchar *>(le));
        data.append(le, 2);
    }
    return data;
}

// The window's item with this objectName. What a Repeater, ListView or Loader
// makes isn't a QObject child of the window, so findChild never finds it; walk
// the items instead. Popups aren't items: find those with findChild.
QQuickItem *item(QQuickItem *from, const QString &name) {
    for (auto *child : from->childItems()) {
        if (child->objectName() == name)
            return child;
        if (auto *found = item(child, name))
            return found;
    }
    return nullptr;
}

// A hyprctl that answers with response.json beside it and counts its calls.
QString fakeHyprctl(const QString &directory) {
#ifdef Q_OS_WIN
    const QString command = directory + QStringLiteral("/hyprctl.cmd");
    write(command, "@echo off\r\necho call>> \"%~dp0calls\"\r\ntype \"%~dp0response.json\"\r\n");
    return command;
#else
    const QString command = directory + "/hyprctl";
    write(command, "#!/bin/bash\necho >> '" + directory.toUtf8() + "/calls'\ncat '" + directory.toUtf8()
                       + "/response.json'\n");
    QFile::setPermissions(command, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
    return command;
#endif
}

QJsonObject readCatalog(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? QJsonDocument::fromJson(file.readAll()).object() : QJsonObject();
}

// The placeholders in a text, sorted: %1 to %99, and the count (%n, %Ln).
QStringList placeholders(const QString &text) {
    static const QRegularExpression placeholder("%L?(?:[1-9][0-9]?|n)");
    QStringList found;
    for (auto it = placeholder.globalMatch(text); it.hasNext();)
        found << it.next().captured();
    found.sort();
    return found;
}

// Every text the sources hand to qsTr() or tr(), and whether a call passes it
// a count. It walks the code a token at a time, so a string never hides a
// comment or the other way round, C++'s adjacent literals join, and QML's
// single quotes count. A text that isn't a literal can't be in a catalog.
QMap<QString, bool> translatables(const QString &folder, QStringList *problems) {
    QMap<QString, bool> found;
    for (const QFileInfo &info : QDir(folder).entryInfoList({"*.qml", "*.js", "*.cpp", "*.h"}, QDir::Files)) {
        QFile file(info.filePath());
        if (!file.open(QIODevice::ReadOnly))
            continue;
        const QString code = QString::fromUtf8(file.readAll());
        qsizetype i = 0;
        auto literal = [&](QString *text) {
            const QChar quote = code[i++];
            for (; i < code.size() && code[i] != quote; ++i) {
                if (code[i] == '\\' && i + 1 < code.size()) {
                    const QChar escaped = code[++i];
                    const int digits = escaped == 'u' ? 4 : escaped == 'x' ? 2 : 0;
                    bool hex = false;
                    const ushort unit = code.mid(i + 1, digits).toUShort(&hex, 16);
                    if (digits && hex) {
                        *text += QChar(unit);
                        i += digits;
                    } else {
                        *text += escaped == 'n' ? QChar('\n') : escaped == 't' ? QChar('\t') : escaped;
                    }
                } else {
                    *text += code[i];
                }
            }
            ++i;
        };
        auto skipSpace = [&] {
            while (i < code.size() && code[i].isSpace())
                ++i;
        };
        while (i < code.size()) {
            const QChar c = code[i];
            if (code.mid(i, 2) == "//") {
                i = code.indexOf('\n', i);
                if (i < 0)
                    break;
            } else if (code.mid(i, 2) == "/*") {
                i = code.indexOf("*/", i + 2);
                if (i < 0)
                    break;
                i += 2;
            } else if (c == '"' || c == '\'') {
                QString skipped;
                literal(&skipped);
            } else if (c.isLetter() || c == '_') {
                const qsizetype start = i;
                while (i < code.size() && (code[i].isLetterOrNumber() || code[i] == '_'))
                    ++i;
                const QString word = code.mid(start, i - start);
                skipSpace();
                if ((word != "qsTr" && word != "tr") || i >= code.size() || code[i] != '(')
                    continue;
                ++i;
                skipSpace();
                if (i >= code.size() || (code[i] != '"' && code[i] != '\'')) {
                    *problems << info.fileName() + ": not a literal: " + code.mid(start, 40);
                    continue;
                }
                QString text;
                do {
                    literal(&text);
                    skipSpace();
                } while (i < code.size() && code[i] == '"');
                int depth = 0, commas = 0;
                while (i < code.size()) {
                    const QChar d = code[i];
                    if (d == '"' || d == '\'') {
                        QString skipped;
                        literal(&skipped);
                        continue;
                    }
                    if (d == '(' || d == '[' || d == '{')
                        ++depth;
                    else if ((d == ')' || d == ']' || d == '}') && depth-- == 0)
                        break;
                    else if (d == ',' && depth == 0)
                        ++commas;
                    ++i;
                }
                found[text] = found.value(text) || commas >= 2;
            } else {
                ++i;
            }
        }
    }
    return found;
}

} // namespace

class VoxTests : public QObject {
    Q_OBJECT

private slots:
    void initTestCase() { QQuickStyle::setStyle("Material"); }

    void storeRoundTripsConfigModesAndHistory() {
        QTemporaryDir dir;
        Store store(dir.path() + "/cfg", dir.path() + "/data", dir.path() + "/run");

        AppConfig cfg = store.loadConfig();
        QCOMPARE(cfg.transcriptionBackend, QString("agy"));
        QCOMPARE(cfg.postProcessBackend, QString("none"));
        QCOMPARE(cfg.language, QString("auto"));
        QVERIFY(cfg.modes.size() >= 7);

        cfg.language = QString("sv");
        cfg.postProcessBackend = QString("codex");
        cfg.codexModel = QString("o3");
        cfg.vocabularyTerms << QString("Räven");
        cfg.replacements.append({QString("foo bar"), QString("FooBar"), false});
        QVERIFY(store.saveConfig(cfg));

        const AppConfig reloaded = store.loadConfig();
        QCOMPARE(reloaded.language, QString("sv"));
        QCOMPARE(reloaded.postProcessBackend, QString("codex"));
        QCOMPARE(reloaded.codexModel, QString("o3"));
        QVERIFY(reloaded.vocabularyTerms.contains("Räven"));

        const QString replaced = Store::applyReplacements("hej foo bar och super whisper!", reloaded.replacements);
        QCOMPARE(replaced, QString("hej FooBar och Superwhisper!"));

        HistoryEntry entry;
        entry.id = "h1";
        entry.timestamp = "2026-12-05T02:00:00";
        entry.modeId = "clean";
        entry.modeName = "Clean Dictation";
        entry.language = "sv";
        entry.transcriptionBackend = "agy";
        entry.postProcessBackend = "codex";
        entry.rawText = "hej";
        entry.finalText = "Hej!";
        QVERIFY(store.appendHistory(entry));
        QCOMPARE(store.loadHistory().size(), 1);
        QCOMPARE(store.loadHistory().first().finalText, QString("Hej!"));
    }

    void pipelinePromptsIncludeSwedishAndVocabulary() {
        const Mode mode = Store::defaultModes().first();
        const QString promptSv = Pipeline::buildAgyAudioPrompt(
            "/tmp/clip.wav", mode, "sv", {"Omarchy", "Göteborg"}, {{"super whisper", "Superwhisper", false}}, false);
        QVERIFY(promptSv.contains("Swedish"));
        QVERIFY(promptSv.contains("å, ä, ö"));
        QVERIFY(promptSv.contains("Omarchy"));
        QVERIFY(promptSv.contains("Göteborg"));
        QVERIFY(promptSv.contains("super whisper -> Superwhisper"));

        const QString promptAuto = Pipeline::buildPostProcessPrompt(
            "hej jag vill testa", mode, "auto", {"Omarchy"}, {});
        QVERIFY(promptAuto.contains("Swenglish"));
        QVERIFY(promptAuto.contains("<transcript>\nhej jag vill testa\n</transcript>"));

        QCOMPARE(Pipeline::cleanModelOutput("```text\n\"Hej världen!\"\n```"), QString("Hej världen!"));
    }

    void pipelineRunsAgyAudioSingleStageAndDelivers() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("clip.wav");
        QVERIFY(write(wav, fakeWavBytes()));

        ToolPaths tools;
        tools.agy = writePythonTool(
            dir.filePath("agy"),
            "import sys\n"
            "with open(r'" + dir.filePath("agy_args").toUtf8() + "', 'w', encoding='utf-8') as f:\n"
            "    for a in sys.argv[1:]:\n"
            "        f.write(a + '\\n')\n"
            "sys.stdout.buffer.write('Hej super whisper på Omarchy!\\n'.encode('utf-8'))\n");
        tools.wlCopy = writePythonTool(
            dir.filePath("wl-copy"),
            "import sys\n"
            "data = sys.stdin.buffer.read()\n"
            "with open(r'" + dir.filePath("clipboard.txt").toUtf8() + "', 'wb') as f:\n"
            "    f.write(data)\n");
        tools.hyprctl = writePythonTool(
            dir.filePath("hyprctl"),
            "import sys\n"
            "with open(r'" + dir.filePath("hypr_calls").toUtf8() + "', 'w', encoding='utf-8') as f:\n"
            "    f.write(' '.join(sys.argv[1:]) + '\\n')\n");
        tools.forceHyprlandPaste = true;

        QVERIFY(!tools.agy.isEmpty());
        QVERIFY(!tools.wlCopy.isEmpty());
        QVERIFY(!tools.hyprctl.isEmpty());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = "agy";
        cfg.postProcessBackend = "none";
        cfg.language = "sv";

        pipeline.runAudioPipeline(wav, cfg, "clean", "sv", true, 1200);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);

        const PipelineResult res = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(res.ok, qPrintable(res.error));
        QCOMPARE(res.finalText, QString("Hej Superwhisper på Omarchy!"));

        QFile argsFile(dir.filePath("agy_args"));
        QVERIFY(argsFile.open(QIODevice::ReadOnly));
        const QString args = QString::fromUtf8(argsFile.readAll());
        QVERIFY(args.contains("--dangerously-skip-permissions"));
        QVERIFY(args.contains("--add-dir"));
        QVERIFY(args.contains(dir.path()));

        QFile clipFile(dir.filePath("clipboard.txt"));
        QVERIFY(clipFile.open(QIODevice::ReadOnly));
        QCOMPARE(QString::fromUtf8(clipFile.readAll()), QString("Hej Superwhisper på Omarchy!"));

        QFile hyprFile(dir.filePath("hypr_calls"));
        QVERIFY(hyprFile.open(QIODevice::ReadOnly));
        QCOMPARE(QString::fromUtf8(hyprFile.readAll()).trimmed(), QString("dispatch o.universal_paste"));
    }

    void agyWorkerHandlesWarmupRequestsModelSwitchAndRecycle() {
        QTemporaryDir dir;
        const QString sockPath = makeTestPipeName(dir, QStringLiteral("vox-agy.sock"));
        const QString spawnsLog = dir.filePath("spawns.log");

        // Fake stream-json agy script that logs each invocation's model, emits init,
        // replies READY on warmup, and echoes prompts back on subsequent turns.
        const QString fakeAgy = writePythonTool(
            dir.filePath("agy"),
            "import json, sys\n"
            "model = ''\n"
            "args = sys.argv[1:]\n"
            "for i, a in enumerate(args):\n"
            "    if a == '--model' and i + 1 < len(args):\n"
            "        model = args[i + 1]\n"
            "with open(r'" + spawnsLog.toUtf8() + "', 'a', encoding='utf-8') as f:\n"
            "    f.write(model + '\\n')\n"
            "print(json.dumps({'event': 'init', 'conversation_id': 'c1'}), flush=True)\n"
            "turn = 0\n"
            "for line in sys.stdin:\n"
            "    line = line.strip()\n"
            "    if not line:\n"
            "        continue\n"
            "    req = json.loads(line)\n"
            "    content = req.get('message', {}).get('content', '')\n"
            "    if turn == 0:\n"
            "        resp = 'READY'\n"
            "    else:\n"
            "        resp = f'[{model}:t{turn}] {content}'\n"
            "    turn += 1\n"
            "    print(json.dumps({'event': 'result', 'result': {'status': 'SUCCESS', 'response': resp}}), flush=True)\n");
        QVERIFY(!fakeAgy.isEmpty());

        AgyWorker worker(sockPath, dir.path(), fakeAgy, 2, 60000);
        QVERIFY(worker.start("model-a"));
        QTRY_VERIFY_WITH_TIMEOUT(worker.isReady(), 5000);

        auto sendReq = [&](const QString &model, const QString &prompt) -> QJsonObject {
            QLocalSocket sock;
            QByteArray reply;
            QEventLoop loop;
            QObject::connect(&sock, &QLocalSocket::readyRead, &loop, [&]() {
                reply.append(sock.readAll());
                if (reply.contains('\n'))
                    loop.quit();
            });
            QObject::connect(&sock, &QLocalSocket::disconnected, &loop, &QEventLoop::quit);
            QTimer::singleShot(5000, &loop, &QEventLoop::quit);

            sock.connectToServer(sockPath);
            if (!sock.waitForConnected(2000))
                return {};
            QJsonObject obj{{"model", model}, {"prompt", prompt}};
            sock.write(QJsonDocument(obj).toJson(QJsonDocument::Compact) + "\n");
            sock.flush();
            if (!reply.contains('\n'))
                loop.exec();
            return QJsonDocument::fromJson(reply.trimmed()).object();
        };

        const QJsonObject r1 = sendReq("model-a", "first");
        QVERIFY(r1.value("ok").toBool());
        QCOMPARE(r1.value("text").toString(), QString("[model-a:t1] first"));
        QCOMPARE(worker.turnsCompleted(), 1);

        // Turn 2 hits maxTurns=2 and triggers a background recycle.
        const QJsonObject r2 = sendReq("model-a", "second");
        QVERIFY(r2.value("ok").toBool());
        QCOMPARE(r2.value("text").toString(), QString("[model-a:t2] second"));
        QTRY_COMPARE_WITH_TIMEOUT(lines(spawnsLog), 2, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(worker.isReady(), 5000);

        // Switching model restarts agy with the new model.
        const QJsonObject r3 = sendReq("model-b", "third");
        QVERIFY(r3.value("ok").toBool());
        QCOMPARE(r3.value("text").toString(), QString("[model-b:t1] third"));
        QCOMPARE(lines(spawnsLog), 3);
    }

    void pipelineUsesWarmWorkerAndFallsBackWhenUnavailable() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("clip.wav");
        QVERIFY(write(wav, fakeWavBytes()));
        const QString sockPath = makeTestPipeName(dir, QStringLiteral("vox-agy.sock"));
        const QString directLog = dir.filePath("direct.log");

        // Fake agy supports both stream-json (for worker) and --print (for direct fallback).
        const QString fakeAgy = writePythonTool(
            dir.filePath("agy"),
            "import json, sys\n"
            "args = sys.argv[1:]\n"
            "if '--input-format' in args:\n"
            "    print(json.dumps({'event': 'init'}), flush=True)\n"
            "    t = 0\n"
            "    for line in sys.stdin:\n"
            "        if not line.strip(): continue\n"
            "        resp = 'READY' if t == 0 else 'from-warm-worker'\n"
            "        t += 1\n"
            "        print(json.dumps({'event': 'result', 'result': {'status': 'SUCCESS', 'response': resp}}), flush=True)\n"
            "else:\n"
            "    with open(r'" + directLog.toUtf8() + "', 'a', encoding='utf-8') as f:\n"
            "        f.write('direct\\n')\n"
            "    print('from-direct-agy')\n");
        QVERIFY(!fakeAgy.isEmpty());

        AgyWorker worker(sockPath, dir.path(), fakeAgy, 8, 60000);
        QVERIFY(worker.start("gemini-4-hydrogen-low"));
        QTRY_VERIFY_WITH_TIMEOUT(worker.isReady(), 5000);

        ToolPaths tools;
        tools.agy = fakeAgy;
        tools.workerSocketPath = sockPath;
        tools.workerRuntimeDir = dir.path();

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);
        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = "agy";
        cfg.postProcessBackend = "none";

        pipeline.runAudioPipeline(wav, cfg, "clean", "en", false, 500);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);
        const PipelineResult warmRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(warmRes.ok, qPrintable(warmRes.error));
        QCOMPARE(warmRes.finalText, QString("from-warm-worker"));
        QCOMPARE(lines(directLog), 0);

        // Stop worker and verify transparent fallback to direct agy.
        worker.stop();
        finishedSpy.clear();
        pipeline.runTextPipeline("hello", cfg, "clean", "agy", "en", false);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);
        const PipelineResult directRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(directRes.ok, qPrintable(directRes.error));
        QCOMPARE(directRes.finalText, QString("from-direct-agy"));
        QCOMPARE(lines(directLog), 1);
    }

    void pipelineCompressesLargeWavWithFfmpeg() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("big.wav");
        QByteArray bigWav = fakeWavBytes();
        bigWav.append(QByteArray(5000, '\0'));
        QVERIFY(write(wav, bigWav));

        ToolPaths tools;
        tools.ffmpeg = writePythonTool(
            dir.filePath("ffmpeg"),
            "import sys\n"
            "with open(r'" + dir.filePath("ffmpeg_args").toUtf8() + "', 'w', encoding='utf-8') as f:\n"
            "    f.write(' '.join(sys.argv[1:]) + '\\n')\n"
            "with open(sys.argv[-1], 'wb') as out:\n"
            "    out.write(b'OggSfakeopusdata')\n");
        tools.agy = writePythonTool(
            dir.filePath("agy"),
            "import sys\n"
            "with open(r'" + dir.filePath("agy_args").toUtf8() + "', 'w', encoding='utf-8') as f:\n"
            "    for a in sys.argv[1:]:\n"
            "        f.write(a + '\\n')\n"
            "print('Compressed transcription.')\n");
        tools.workerSocketPath = makeTestPipeName(dir, QStringLiteral("missing-worker.sock"));
        tools.workerRuntimeDir = dir.path();

        QVERIFY(!tools.ffmpeg.isEmpty());
        QVERIFY(!tools.agy.isEmpty());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);
        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = "agy";
        cfg.postProcessBackend = "none";

        pipeline.runAudioPipeline(wav, cfg, "clean", "en", false, 2000);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);
        const PipelineResult res = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(res.ok, qPrintable(res.error));
        QCOMPARE(res.finalText, QString("Compressed transcription."));

        QFile ffArgs(dir.filePath("ffmpeg_args"));
        QVERIFY(ffArgs.open(QIODevice::ReadOnly));
        const QString ffStr = QString::fromUtf8(ffArgs.readAll());
        QVERIFY(ffStr.contains("-c:a libopus"));
        QVERIFY(ffStr.contains("-b:a 24k"));

        QFile agyArgs(dir.filePath("agy_args"));
        QVERIFY(agyArgs.open(QIODevice::ReadOnly));
        QVERIFY(QString::fromUtf8(agyArgs.readAll()).contains(".ogg"));
        // Temporary .ogg must be cleaned up after completion.
        QVERIFY(QDir(dir.path()).entryList({"*.ogg"}, QDir::Files).isEmpty());
    }

    void storeSavesOpenAiConfigWithOwnerOnlyPermissions() {
        QTemporaryDir dir;
        Store store(dir.path() + "/cfg", dir.path() + "/data", dir.path() + "/run");

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("openai");
        cfg.openaiApiKey = QStringLiteral("sk-test-secret-123");
        cfg.openaiModel = QStringLiteral("gpt-4o-transcribe");
        cfg.openaiBaseUrl = QStringLiteral("http://127.0.0.1:9999/v1/audio/transcriptions");
        cfg.borderGlow = false;
        cfg.glowIntensity = 0.45;
        QVERIFY(store.saveConfig(cfg));

        const QFileInfo info(store.configPath());
        QVERIFY(info.exists());
#ifdef Q_OS_WIN
        {
            QFile rawCfg(store.configPath());
            QVERIFY(rawCfg.open(QIODevice::ReadOnly));
            const QByteArray rawBytes = rawCfg.readAll();
            QVERIFY(rawBytes.contains("dpapi:"));
            QVERIFY(!rawBytes.contains("sk-test-secret-123"));
        }
#else
        QCOMPARE(info.permissions() & (QFile::ReadGroup | QFile::WriteGroup | QFile::ReadOther | QFile::WriteOther),
                 QFileDevice::Permissions());
#endif

        const AppConfig reloaded = store.loadConfig();
        QCOMPARE(reloaded.transcriptionBackend, QString("openai"));
        QCOMPARE(reloaded.openaiApiKey, QString("sk-test-secret-123"));
        QCOMPARE(reloaded.openaiModel, QString("gpt-4o-transcribe"));
        QCOMPARE(reloaded.openaiBaseUrl, QString("http://127.0.0.1:9999/v1/audio/transcriptions"));
        QCOMPARE(reloaded.borderGlow, false);
        QCOMPARE(reloaded.glowIntensity, 0.45);

        cfg.glowIntensity = 2.5;
        QVERIFY(store.saveConfig(cfg));
        QCOMPARE(store.loadConfig().glowIntensity, 1.0);
        cfg.glowIntensity = 0.01;
        QVERIFY(store.saveConfig(cfg));
        QCOMPARE(store.loadConfig().glowIntensity, 0.10);
    }

    void pipelineUploadsToOpenAiCompatibleEndpoint() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("clip.wav");
        QVERIFY(write(wav, fakeWavBytes()));

        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));

        QByteArray capturedRequest;
        bool returnError = false;

        connect(&server, &QTcpServer::newConnection, this, [&]() {
            while (QTcpSocket *sock = server.nextPendingConnection()) {
                auto buf = std::make_shared<QByteArray>();
                auto expectedLen = std::make_shared<qsizetype>(-1);
                auto headerEnd = std::make_shared<qsizetype>(-1);
                connect(sock, &QTcpSocket::readyRead, this, [&, sock, buf, expectedLen, headerEnd]() {
                    buf->append(sock->readAll());
                    if (*headerEnd < 0) {
                        *headerEnd = buf->indexOf("\r\n\r\n");
                        if (*headerEnd >= 0) {
                            const QByteArray hdrs = buf->left(*headerEnd);
                            const QRegularExpression clRe(QStringLiteral("Content-Length:\\s*(\\d+)"),
                                                          QRegularExpression::CaseInsensitiveOption);
                            const auto m = clRe.match(QString::fromLatin1(hdrs));
                            *expectedLen = m.hasMatch() ? m.captured(1).toLongLong() : 0;
                        }
                    }
                    if (*headerEnd >= 0 && buf->size() >= *headerEnd + 4 + *expectedLen) {
                        capturedRequest = *buf;
                        const QByteArray body = returnError
                                                    ? QByteArrayLiteral("{\"error\":{\"message\":\"Invalid API key\"}}")
                                                    : QByteArrayLiteral(
                                                          "{\"text\":\"Hej super whisper\","
                                                          "\"usage\":{\"type\":\"tokens\",\"input_tokens\":42,"
                                                          "\"input_token_details\":{\"text_tokens\":10,\"audio_tokens\":32},"
                                                          "\"output_tokens\":15,\"total_tokens\":57}}");
                        const QByteArray status = returnError ? QByteArrayLiteral("401 Unauthorized")
                                                              : QByteArrayLiteral("200 OK");
                        sock->write("HTTP/1.1 " + status
                                    + "\r\nContent-Type: application/json\r\nContent-Length: "
                                    + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
                        sock->flush();
                        sock->disconnectFromHost();
                    }
                });
                connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
            }
        });

        ToolPaths tools;
        tools.ffmpeg.clear();
        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("openai");
        cfg.postProcessBackend = QStringLiteral("none");
        cfg.openaiApiKey = QStringLiteral("sk-unit-test");
        cfg.openaiModel = QStringLiteral("gpt-4o-mini-transcribe");
        cfg.openaiBaseUrl = QStringLiteral("http://127.0.0.1:%1/v1/audio/transcriptions").arg(server.serverPort());

        pipeline.runAudioPipeline(wav, cfg, QStringLiteral("clean"), QStringLiteral("sv"), false, 900);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);

        const PipelineResult okRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(okRes.ok, qPrintable(okRes.error));
        QCOMPARE(okRes.finalText, QString("Hej Superwhisper"));
        QCOMPARE(okRes.usages.size(), 1);
        QCOMPARE(okRes.usages.first().backend, QString("openai"));
        QCOMPARE(okRes.usages.first().model, QString("gpt-4o-mini-transcribe"));
        QCOMPARE(okRes.usages.first().inputTokens, qint64(42));
        QCOMPARE(okRes.usages.first().audioInputTokens, qint64(32));
        QCOMPARE(okRes.usages.first().textInputTokens, qint64(10));
        QCOMPARE(okRes.usages.first().outputTokens, qint64(15));
        QCOMPARE(okRes.usages.first().totalTokens, qint64(57));
        QVERIFY(capturedRequest.toLower().contains("authorization: bearer sk-unit-test"));
        QVERIFY(capturedRequest.contains("name=\"model\""));
        QVERIFY(capturedRequest.contains("gpt-4o-mini-transcribe"));
        QVERIFY(capturedRequest.contains("name=\"language\""));
        QVERIFY(capturedRequest.contains("\r\n\r\nsv\r\n"));
        QVERIFY(capturedRequest.contains("name=\"prompt\""));
        QVERIFY(capturedRequest.contains("Omarchy"));
        QVERIFY(capturedRequest.contains("filename=\"audio.wav\""));

        // Verify HTTP error body is surfaced cleanly.
        returnError = true;
        finishedSpy.clear();
        pipeline.runAudioPipeline(wav, cfg, QStringLiteral("clean"), QStringLiteral("sv"), false, 900);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);
        const PipelineResult errRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY(!errRes.ok);
        QVERIFY(errRes.error.contains("Invalid API key"));
    }

    void storeRecordsAndResetsModelUsage() {
        QTemporaryDir dir;
        Store store(dir.path() + "/cfg", dir.path() + "/data", dir.path() + "/run");
        TokenUsage u1;
        u1.backend = QStringLiteral("openai");
        u1.model = QStringLiteral("gpt-4o-mini-transcribe");
        u1.inputTokens = 100;
        u1.audioInputTokens = 80;
        u1.textInputTokens = 20;
        u1.outputTokens = 30;
        u1.totalTokens = 130;
        u1.audioSeconds = 4.5;

        TokenUsage u2 = u1;
        u2.inputTokens = 50;
        u2.audioInputTokens = 50;
        u2.textInputTokens = 0;
        u2.outputTokens = 10;
        u2.totalTokens = 60;
        u2.audioSeconds = 2.0;

        TokenUsage u3;
        u3.backend = QStringLiteral("codex");
        u3.model = QStringLiteral("o3");
        u3.inputTokens = 300;
        u3.outputTokens = 90;
        u3.totalTokens = 390;

        QVERIFY(store.recordUsage({u1}));
        QVERIFY(store.recordUsage({u2, u3}));

        const QList<ModelUsageStats> stats = store.loadUsage();
        QCOMPARE(stats.size(), 2);
        QCOMPARE(stats[0].model, QString("o3"));
        QCOMPARE(stats[0].requests, qint64(1));
        QCOMPARE(stats[0].totalTokens, qint64(390));

        QCOMPARE(stats[1].model, QString("gpt-4o-mini-transcribe"));
        QCOMPARE(stats[1].requests, qint64(2));
        QCOMPARE(stats[1].inputTokens, qint64(150));
        QCOMPARE(stats[1].audioInputTokens, qint64(130));
        QCOMPARE(stats[1].textInputTokens, qint64(20));
        QCOMPARE(stats[1].outputTokens, qint64(40));
        QCOMPARE(stats[1].totalTokens, qint64(190));
        QCOMPARE(stats[1].audioSeconds, 6.5);

        QVERIFY(store.resetUsage());
        QVERIFY(store.loadUsage().isEmpty());
    }

    void pipelineParsesCodexUsageJsonl() {
        const QByteArray jsonl =
            "{\"type\":\"thread.started\",\"thread_id\":\"t1\"}\n"
            "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":1200,\"cached_input_tokens\":400,"
            "\"output_tokens\":85}}\n";
        const TokenUsage u = Pipeline::parseCodexUsage(jsonl, QByteArray(), QStringLiteral("gpt-5"));
        QCOMPARE(u.backend, QString("codex"));
        QCOMPARE(u.model, QString("gpt-5"));
        QCOMPARE(u.inputTokens, qint64(1200));
        QCOMPARE(u.textInputTokens, qint64(800));
        QCOMPARE(u.outputTokens, qint64(85));
        QCOMPARE(u.totalTokens, qint64(1285));
    }

    void pipelineDetectsWavTailRmsAndHardwareHoldTimeout() {
        QTemporaryDir dir;
        // Silent 16 kHz s16le WAV (~1 second).
        const QString silentWav = dir.filePath("silent.wav");
        QByteArray silentData = fakeWavBytes().left(44);
        silentData.append(QByteArray(32000, '\0'));
        QVERIFY(write(silentWav, silentData));
        QVERIFY(Pipeline::wavTailRms(silentWav, 600) < 10.0);
        QVERIFY(!Pipeline::isLikelyHardwareHoldTimeout(9000, silentWav));

        // Speech-amplitude sine wave (~1000 RMS).
        const QString speechWav = dir.filePath("speech.wav");
        QByteArray speechData = fakeWavBytes().left(44);
        for (int i = 0; i < 16000; ++i) {
            const qint16 sample = static_cast<qint16>(1400.0 * std::sin(2.0 * 3.14159265 * 440.0 * i / 16000.0));
            char bytes[2];
            qToLittleEndian(sample, bytes);
            speechData.append(bytes, 2);
        }
        QVERIFY(write(speechWav, speechData));
        QVERIFY(Pipeline::wavTailRms(speechWav, 600) > 500.0);
        QVERIFY(Pipeline::isLikelyHardwareHoldTimeout(9000, speechWav));
        QVERIFY(!Pipeline::isLikelyHardwareHoldTimeout(4000, speechWav));
        QVERIFY(!Pipeline::isLikelyHardwareHoldTimeout(10500, speechWav));
    }

    void pipelineRunsTwoStageAgyAndCodex() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("clip.wav");
        QVERIFY(write(wav, fakeWavBytes()));

        ToolPaths tools;
        tools.agy = writePythonTool(
            dir.filePath("agy"),
            "print('um write a function for anti-gravity')\n");
        tools.codex = writePythonTool(
            dir.filePath("codex"),
            "import sys\n"
            "args = sys.argv[1:]\n"
            "out = ''\n"
            "i = 0\n"
            "while i < len(args):\n"
            "    if args[i] == '-o' and i + 1 < len(args):\n"
            "        out = args[i + 1]\n"
            "        i += 2\n"
            "        continue\n"
            "    i += 1\n"
            "with open(out, 'w', encoding='utf-8') as f:\n"
            "    f.write('Write a clean function for anti-gravity.')\n");
        QVERIFY(!tools.agy.isEmpty());
        QVERIFY(!tools.codex.isEmpty());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = "agy";
        cfg.postProcessBackend = "codex";
        cfg.codexModel = "o3";

        pipeline.runAudioPipeline(wav, cfg, "code-prompt", "en", false, 800);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);

        const PipelineResult res = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(res.ok, qPrintable(res.error));
        QCOMPARE(res.rawText, QString("um write a function for anti-gravity"));
        QCOMPARE(res.finalText, QString("Write a clean function for Antigravity."));
    }

    void pipelineSupportsSuperwhisperAndCustomSttErrors() {
        QTemporaryDir dir;
        const QString wav = dir.filePath("clip.wav");
        QVERIFY(write(wav, fakeWavBytes()));

        ToolPaths tools;
        tools.superwhisper = writePythonTool(
            dir.filePath("superwhisper"),
            "print('{\"text\": \"raw from superwhisper\"}')\n");
        tools.agy = writePythonTool(
            dir.filePath("agy"),
            "print('Polished from Superwhisper.')\n");
        QVERIFY(!tools.superwhisper.isEmpty());
        QVERIFY(!tools.agy.isEmpty());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = "superwhisper";
        cfg.postProcessBackend = "agy";
        pipeline.runAudioPipeline(wav, cfg, "clean", "en", false, 500);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);

        const PipelineResult okRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY(okRes.ok);
        QCOMPARE(okRes.rawText, QString("raw from superwhisper"));
        QCOMPARE(okRes.finalText, QString("Polished from Superwhisper."));

        // Missing custom command propagates an error cleanly.
        finishedSpy.clear();
        cfg.transcriptionBackend = "custom";
        cfg.customSttCommand.clear();
        pipeline.runAudioPipeline(wav, cfg, "clean", "en", false, 500);
        QTRY_COMPARE(finishedSpy.count(), 1);
        QVERIFY(!finishedSpy.at(0).at(0).value<PipelineResult>().ok);
    }

    void themeFallsBack() {
        QTemporaryDir dir;
        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QColor("#FFD60A"));
        QCOMPARE(theme.accentForeground(), QColor("black"));
        QVERIFY(!theme.light());
        QCOMPARE(theme.radius(), 0);
    }

    void themeReadsThePalette() {
        QTemporaryDir dir;
        QVERIFY(QDir(dir.path()).mkpath("theme"));
        QVERIFY(write(dir.path() + "/theme/colors.toml", "mode = \"light\"\n"
                                                         "theme_type = \"dark\"\n"
                                                         "accent = \"#112233\"\n"
                                                         "bg = #fafafa # paper\n"
                                                         "foreground = '#202020'\n"
                                                         "color1 = \"#aa0000\"\n"));

        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QColor("#112233"));
        QCOMPARE(theme.accentForeground(), QColor("white"));
        QCOMPARE(theme.background(), QColor("#fafafa"));
        QCOMPARE(theme.foreground(), QColor("#202020"));
        QCOMPARE(theme.colors().value("red").value<QColor>(), QColor("#aa0000"));
        QVERIFY(theme.light());
    }

    void themeAsksHyprlandAgainOnlyWhenItReloads() {
        QTemporaryDir dir, hypr;
        const QString command = fakeHyprctl(hypr.path());
        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":4}"));
        QLocalServer events;
        QVERIFY(events.listen(makeTestPipeName(hypr, QStringLiteral("events.sock"))));

        Theme theme(dir.path(), nullptr, command, events.fullServerName());
        QTRY_VERIFY(events.hasPendingConnections());
        QLocalSocket *hyprland = events.nextPendingConnection();
        QTRY_COMPARE(lines(hypr.filePath("calls")), 2);
        QTRY_COMPARE(theme.radius(), 4);

        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":10}"));
        QTest::qWait(300);
        QCOMPARE(lines(hypr.filePath("calls")), 2);
        hyprland->write("activewindow>>kitty,~\nconfigrel");
        hyprland->flush();
        QTest::qWait(100);
        QCOMPARE(lines(hypr.filePath("calls")), 2);
        hyprland->write("oaded>>\n");
        QTRY_COMPARE(theme.radius(), 10);
        QCOMPARE(lines(hypr.filePath("calls")), 3);
    }

    void themeReachesHyprlandOnceItListens() {
        QTemporaryDir dir, hypr;
        const QString command = fakeHyprctl(hypr.path());
        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":4}"));
        const QString eventsName = makeTestPipeName(hypr, QStringLiteral("events.sock"));
        Theme theme(dir.path(), nullptr, command, eventsName);
        QTRY_COMPARE(theme.radius(), 4);

        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":8}"));
        QLocalServer events;
        QVERIFY(events.listen(eventsName));
        QTRY_VERIFY_WITH_TIMEOUT(events.hasPendingConnections(), 5000);
        QTRY_COMPARE(theme.radius(), 8);
    }

    void translatorFallsBackToEnglish() {
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.language(), QString("en"));
        QVERIFY(translator.translate("Main", "Save").isNull());
    }

    void translatorFollowsSwedishAndDanishCatalogs() {
        QTemporaryDir dir;
        QVERIFY(write(dir.path() + "/language", "sv\n"));
        Translator svTranslator(dir.path() + "/language", ":/i18n");
        QCOMPARE(svTranslator.language(), QString("sv"));
        QCOMPARE(svTranslator.translate("Main", "Dictation History"), QString("Dikteringshistorik"));

        QVERIFY(write(dir.path() + "/language", "da\n"));
        QTRY_COMPARE(svTranslator.language(), QString("da"));
        QCOMPARE(svTranslator.translate("Main", "Dictation History"), QString("Dikteringshistorik"));
    }

    void translatorPicksPluralForms() {
        QTemporaryDir dir;
        QVERIFY(write(dir.path() + "/language", "ru\n"));
        QVERIFY(write(dir.path() + "/en.json", R"({"%n clips": {"one": "%n clip", "other": "%n clips"},
                                                   "%n files": {"one": "%n file", "other": "%n files"}})"));
        QVERIFY(write(dir.path() + "/ru.json", R"({"%n clips": {"one": "%n клип", "few": "%n клипа", "many": "%n клипов", "other": "%n клипа"}})"));

        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 21), QString("%n клип"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 22), QString("%n клипа"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 25), QString("%n клипов"));
        QCOMPARE(translator.translate("Main", "%n files", nullptr, 21), QString("%n files"));
    }

    void englishCatalogListsEveryString() {
        const QString sources = QFileInfo(QFINDTESTDATA("../src/Main.qml")).absolutePath();
        QStringList problems;
        const QMap<QString, bool> used = translatables(sources, &problems);
        const QJsonObject english = readCatalog(sources + "/i18n/en.json");
        for (auto it = used.begin(); it != used.end(); ++it) {
            const QJsonValue value = english.value(it.key());
            if (value.isUndefined())
                problems << "missing from en.json: " + it.key();
            else if (it.value() && (value.toObject().keys() != QStringList{"one", "other"}
                                    || value.toObject().value("other").toString() != it.key()))
                problems << "counted, so needs its one and other forms: " + it.key();
            else if (!it.value() && value.toString() != it.key())
                problems << "should be itself: " + it.key();
        }
        for (const QString &key : english.keys())
            if (!used.contains(key))
                problems << "in en.json but no source translates it: " + key;
        QVERIFY2(problems.isEmpty(), qPrintable(problems.join('\n')));
    }

    void catalogsMatchTheEnglishOne() {
        const QString folder = QFileInfo(QFINDTESTDATA("../src/i18n/en.json")).absolutePath();
        const QJsonObject english = readCatalog(folder + "/en.json");
        QStringList problems;
        for (const QFileInfo &file : QDir(folder).entryInfoList({"*.json"}, QDir::Files)) {
            const QString code = file.completeBaseName();
            const QJsonObject catalog = readCatalog(file.filePath());
            if (catalog.isEmpty())
                problems << code + ": not a JSON object, or empty";
            QSet<QString> categories{"other", Translator::pluralCategory(code, 1000000)};
            for (long long n = 0; n <= 1000; ++n)
                categories << Translator::pluralCategory(code, n);
            for (auto it = catalog.begin(); it != catalog.end(); ++it) {
                const QString where = code + ": " + it.key() + ": ";
                const QJsonValue source = english.value(it.key());
                if (source.isUndefined()) {
                    problems << where + "not in en.json";
                } else if (source.isString()) {
                    if (!it.value().isString() || it.value().toString().isEmpty())
                        problems << where + "needs a translation";
                    else if (placeholders(it.value().toString()) != placeholders(it.key()))
                        problems << where + "has other placeholders than the English";
                } else {
                    const QJsonObject forms = it.value().toObject();
                    const QStringList wanted = placeholders(source.toObject().value("other").toString());
                    for (const QString &category : categories)
                        if (forms.value(category).toString().isEmpty())
                            problems << where + "needs its " + category + " form";
                    for (auto form = forms.begin(); form != forms.end(); ++form) {
                        const QStringList has = placeholders(form.value().toString());
                        QStringList needed = wanted;
                        if (form.key() != "other")
                            needed.removeIf([&](const QString &p) { return p.endsWith('n') && !has.contains(p); });
                        if (has != needed)
                            problems << where + form.key() + " has other placeholders than the English";
                    }
                }
            }
        }
        QVERIFY2(problems.isEmpty(), qPrintable(problems.join('\n')));
    }

    void windowLoadsAndAnswersTheKeyboard() {
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language");
        QCoreApplication::installTranslator(&translator);
        Theme theme(dir.path());

        Store store(dir.path() + "/cfg", dir.path() + "/data", dir.path() + "/run");
        Backend backend(store);

        QQmlApplicationEngine engine;
        QStringList warnings;
        connect(&engine, &QQmlEngine::warnings, this, [&](const QList<QQmlError> &errors) {
            for (const auto &error : errors)
                warnings << error.toString();
        });
        engine.rootContext()->setContextProperty("translator", &translator);
        engine.rootContext()->setContextProperty("theme", &theme);
        engine.rootContext()->setContextProperty("backend", &backend);
        engine.load(QUrl("qrc:/Main.qml"));
        QVERIFY(!engine.rootObjects().isEmpty());
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        QVERIFY(window);
        QVERIFY(QTest::qWaitForWindowExposed(window));
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));

        auto *button = item(window->contentItem(), "recordButton");
        QVERIFY(button);
        QCOMPARE(button->property("contentItem").value<QQuickItem *>()->property("color").value<QColor>(),
                 theme.accentForeground());

        auto *stack = item(window->contentItem(), "pageStack");
        QVERIFY(stack);
        QCOMPARE(stack->property("currentIndex").toInt(), 0);

        QTest::keyClick(window, Qt::Key_2);
        QCOMPARE(stack->property("currentIndex").toInt(), 1);
        QTest::keyClick(window, Qt::Key_3);
        QCOMPARE(stack->property("currentIndex").toInt(), 2);

        // Add a vocabulary term directly via backend and verify update.
        backend.addVocabularyTerm("Skåne");
        QVERIFY(backend.vocabularyTerms().contains("Skåne"));

        QTest::keyClick(window, Qt::Key_4);
        QCOMPARE(stack->property("currentIndex").toInt(), 3);
        QTest::keyClick(window, Qt::Key_5);
        QCOMPARE(stack->property("currentIndex").toInt(), 4);
        backend.setLanguage("sv");
        backend.setPostProcessBackend("codex");
        QCOMPARE(backend.language(), QString("sv"));
        QCOMPARE(backend.postProcessBackend(), QString("codex"));

        auto *help = window->findChild<QObject *>("help");
        QVERIFY(help);
        QTest::keyClick(window, '?');
        QTRY_VERIFY(help->property("opened").toBool());
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!help->property("visible").toBool());

        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join('\n')));
        QCoreApplication::removeTranslator(&translator);
    }

    void glowMeterSendsOnlyWindowedLevels() {
        QTemporaryDir dir;
        const Store store(dir.path(), dir.path(), dir.path());
        QLocalServer server;
        QVERIFY(server.listen(store.glowSocketPath()));
        GlowMeter meter(store.glowSocketPath());
        QTRY_VERIFY(server.hasPendingConnections());
        QLocalSocket *stream = server.nextPendingConnection();
        QVERIFY(stream);

        QByteArray pcm(1120 * 2, '\0');
        meter.feed(QByteArrayView(pcm).first(111));
        QVERIFY(!stream->canReadLine());
        meter.feed(QByteArrayView(pcm).sliced(111));
        QTRY_VERIFY(stream->canReadLine());
        QCOMPARE(stream->readLine(), QByteArray("{\"level\":0.000}\n"));

        // Alternating signs at -30 dBFS should give a level of 0.5 even
        // when an input buffer ends in the middle of a 16-bit sample.
        for (int i = 0; i < 1120; ++i)
            qToLittleEndian<qint16>(i % 2 ? -1036 : 1036, pcm.data() + 2 * i);
        meter.feed(QByteArrayView(pcm).first(113));
        meter.feed(QByteArrayView(pcm).sliced(113));
        QTRY_VERIFY(stream->canReadLine());
        QCOMPARE(stream->readLine(), QByteArray("{\"level\":0.500}\n"));
        for (int i = 0; i < 1120; ++i)
            qToLittleEndian<qint16>(-32768, pcm.data() + 2 * i);
        meter.feed(pcm);
        QTRY_VERIFY(stream->canReadLine());
        QCOMPARE(stream->readLine(), QByteArray("{\"level\":1.000}\n"));
    }

    void glowMeterReconnectsAfterColdStart() {
        QTemporaryDir dir;
        const Store store(dir.path(), dir.path(), dir.path());
        GlowMeter meter(store.glowSocketPath());
        QLocalServer server;
        QVERIFY(server.listen(store.glowSocketPath()));
        const QByteArray silence(1120 * 2, '\0');
        QTRY_VERIFY_WITH_TIMEOUT((meter.feed(silence), server.hasPendingConnections()), 2000);
        QLocalSocket *stream = server.nextPendingConnection();
        QVERIFY(stream);
        meter.feed(silence);
        QTRY_VERIFY(stream->canReadLine());
        QCOMPARE(stream->readLine(), QByteArray("{\"level\":0.000}\n"));
    }

    void glowVoiceFollowsListeningOnly() {
        GlowController controller(QStringLiteral("hidden"));
        controller.setVoiceLevel(1.0);
        controller.setPhase(QStringLiteral("listening"));
        QCOMPARE(controller.voiceLevel(0), 0.0);
        controller.setVoiceLevel(0.7);
        QCOMPARE(controller.voiceLevel(0), 0.7);
        controller.setPreview(true);
        controller.setVoiceLevel(1.0);
        QCOMPARE(controller.voiceLevel(0), 0.45);
        controller.setPreview(false);
        QCOMPARE(controller.voiceLevel(0), 0.0);
        controller.setVoiceLevel(1.2);
        QCOMPARE(controller.voiceLevel(0), 1.0);
        controller.setPhase(QStringLiteral("transcribing"));
        QCOMPARE(controller.voiceLevel(0), 0.0);
        controller.setPhase(QStringLiteral("listening"));
        QCOMPARE(controller.voiceLevel(0), 0.0);
        controller.setVoiceLevel(0.9);
        QTRY_COMPARE_WITH_TIMEOUT(controller.voiceLevel(0), 0.0, 1000);
    }

    void glowOverlayLoadsCleanly() {
        QTemporaryDir dir;
        Translator translator(dir.path());
        QCoreApplication::installTranslator(&translator);
        GlowController controller(QStringLiteral("listening"), QStringLiteral("Clean Dictation"), {}, 0.75);
        auto *storm = new StormItem();

        QQuickView view;
        view.setResizeMode(QQuickView::SizeRootObjectToView);
        view.setColor(Qt::transparent);
        QStringList warnings;
        connect(view.engine(), &QQmlEngine::warnings, this, [&](const QList<QQmlError> &errors) {
            for (const auto &error : errors)
                warnings << error.toString();
        });
        view.rootContext()->setContextProperty(QStringLiteral("glow"), &controller);
        view.rootContext()->setContextProperty(QStringLiteral("storm"), storm);
        view.setSource(QUrl(QStringLiteral("qrc:/GlowOverlay.qml")));
        QCOMPARE(view.status(), QQuickView::Ready);
        QVERIFY(view.rootObject() != nullptr);
        storm->setParentItem(view.rootObject());
        view.resize(640, 360);
        view.show();
        QVERIFY(QTest::qWaitForWindowExposed(&view));

        auto *host = view.rootObject()->findChild<QQuickItem *>(QStringLiteral("stormHost"));
        QVERIFY(host);
        QTRY_COMPARE(host->size(), QSizeF(640, 360));
        controller.setGlowMargins(32, 0);
        QTRY_COMPARE(host->mapToScene(QPointF()), QPointF(0, 32));
        QTRY_COMPARE(host->size(), QSizeF(640, 328));
        controller.setGlowMargins(32, 56);
        QTRY_COMPARE(host->size(), QSizeF(640, 272));
        QTRY_COMPARE(host->mapToScene(QPointF()), QPointF(0, 32));
        controller.setGlowMargins(240, 240);
        QTRY_COMPARE(host->height(), 200.0);
        controller.setGlowMargins(0, 0);
        QTRY_COMPARE(host->size(), QSizeF(640, 360));

#ifdef Q_OS_WIN
        QVERIFY(QFile::exists(QStringLiteral(":/shaders/storm.frag.qsb")));
        auto *shader = view.rootObject()->findChild<QQuickItem *>(QStringLiteral("windowsLightning"));
        auto *badge = view.rootObject()->findChild<QQuickItem *>(QStringLiteral("windowsBadge"));
        QVERIFY(shader && badge);
        controller.setGlowInset(9);
        controller.setGlowIntensity(0.76);
        QTRY_COMPARE(shader->property("u_border").value<QVector4D>(), QVector4D(9, 42, 1, 0.76f));
        QTRY_COMPARE(shader->property("u_badge").value<QVector4D>().x(), float(badge->width() / 2));
        if (QGuiApplication::platformName() == QLatin1String("windows")) {
            // The offscreen plugin cannot validate HLSL. CTest runs this again
            // with D3D11 WARP so a missing or broken shader fails on CI.
            QCOMPARE(view.rendererInterface()->graphicsApi(), QSGRendererInterface::Direct3D11);
            controller.setPreview(true);
            if (!controller.reducedMotion())
                QTRY_VERIFY(shader->property("u_screen").value<QVector4D>().w() > 0);
            QTRY_COMPARE(shader->property("u_state").value<QVector4D>().w(), 1.0f);
            const QImage frame = view.grabWindow();
            QVERIFY(!frame.isNull());
            int lit = 0;
            for (int y = frame.height() / 4; y < 3 * frame.height() / 4; ++y) {
                for (int x = 0; x < frame.width() / 8; ++x)
                    if (frame.pixelColor(x, y).value() > 160 && frame.pixelColor(x, y).alpha() > 100)
                        ++lit;
            }
            QVERIFY2(lit > 30, "No lightning rendered on the left border");
            QVERIFY(frame.pixelColor(frame.width() / 2, frame.height() / 2).value() < 30);

            const qreal originalBadgeY = badge->mapToScene(QPointF()).y();
            controller.setGlowMargins(32, 56);
            QTRY_COMPARE(shader->height(), 272.0);
            QTRY_COMPARE(badge->mapToScene(QPointF()).y(), originalBadgeY + 32);
            auto clearMargins = [&]() {
                const QImage moved = view.grabWindow();
                if (moved.isNull())
                    return false;
                const qreal scale = moved.height() / 360.0;
                int visible = 0;
                for (int y = 0; y < moved.height(); ++y) {
                    const bool outside = y < 31 * scale || y > 305 * scale;
                    for (int x = 0; x < moved.width(); ++x) {
                        const QColor pixel = moved.pixelColor(x, y);
                        if (pixel.alpha() > 0 && pixel.value() > 20) {
                            if (outside)
                                return false;
                            ++visible;
                        }
                    }
                }
                return visible > 100;
            };
            QTRY_VERIFY_WITH_TIMEOUT(clearMargins(), 2500);
            controller.setGlowMargins(0, 0);
            QTRY_COMPARE(shader->height(), 360.0);
        }
        controller.setPhase(QStringLiteral("transcribing"));
        QTRY_COMPARE(shader->property("u_state").value<QVector4D>().x(), 1.0f);
        controller.setPhase(QStringLiteral("done"));
        QTRY_COMPARE(shader->property("u_state").value<QVector4D>().y(), 1.0f);
        controller.setMessage(QString(300, QLatin1Char('x')));
        controller.setPhase(QStringLiteral("error"));
        QTRY_COMPARE(shader->property("u_state").value<QVector4D>().z(), 1.0f);
        QTRY_VERIFY(badge->height() > 41 && badge->width() <= view.width());
#endif

        QSignalSpy fadeSpy(&controller, &GlowController::fadeOutFinished);
        controller.setPhase(QStringLiteral("hidden"));
        QTRY_COMPARE_WITH_TIMEOUT(fadeSpy.count(), 1, 2500);
        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join('\n')));
        QCoreApplication::removeTranslator(&translator);
    }

    void cliTranscribeEmptyFileExitsPromptly() {
        QTemporaryDir dir;
        const QString emptyWav = dir.filePath(QStringLiteral("empty.wav"));
        QVERIFY(write(emptyWav, QByteArray()));

        QProcess proc;
        QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
        env.insert(QStringLiteral("VOX_CONFIG_DIR"), dir.filePath(QStringLiteral("cfg")));
        env.insert(QStringLiteral("VOX_DATA_DIR"), dir.filePath(QStringLiteral("data")));
        env.insert(QStringLiteral("VOX_RUNTIME_DIR"), dir.filePath(QStringLiteral("run")));
        proc.setProcessEnvironment(env);

#ifdef Q_OS_WIN
        const QString voxBin = QCoreApplication::applicationDirPath() + QStringLiteral("/vox.exe");
#else
        const QString voxBin = QCoreApplication::applicationDirPath() + QStringLiteral("/vox");
#endif
        QVERIFY(QFileInfo::exists(voxBin));
        proc.start(voxBin, {QStringLiteral("transcribe"), emptyWav, QStringLiteral("--no-paste"), QStringLiteral("--json")});
        QVERIFY(proc.waitForStarted(2000));
        QVERIFY2(proc.waitForFinished(3000), "vox transcribe hung on empty audio");
        QVERIFY(proc.exitCode() != 0);

        const QJsonDocument doc = QJsonDocument::fromJson(proc.readAllStandardOutput());
        QVERIFY(doc.isObject());
        QCOMPARE(doc.object().value(QStringLiteral("ok")).toBool(), false);
    }

    void deliverTextSkipsPasteOnWlCopyFailure() {
        QTemporaryDir dir;
        const QString marker = dir.filePath(QStringLiteral("pasted"));

        ToolPaths tools;
        tools.wlCopy = writePythonTool(dir.filePath("wl-copy"), "import sys; sys.exit(1)\n");
        tools.hyprctl = writePythonTool(
            dir.filePath("hyprctl"),
            "open(r'" + marker.toUtf8() + "', 'w').close()\n");
        tools.forceHyprlandPaste = true;
        QVERIFY(!tools.wlCopy.isEmpty());
        QVERIFY(!tools.hyprctl.isEmpty());

        Pipeline pipeline(tools);
        bool done = false;
        pipeline.deliverText(QStringLiteral("hello"), true, [&done]() { done = true; });
        QTRY_VERIFY_WITH_TIMEOUT(done, 3000);
        QTest::qWait(150);
        QVERIFY(!QFile::exists(marker));
    }

    void cancelDuringDeliveryPreventsPaste() {
        QTemporaryDir dir;
        const QString copied = dir.filePath(QStringLiteral("copied"));
        const QString pasted = dir.filePath(QStringLiteral("pasted"));

        ToolPaths tools;
        tools.wlCopy = writePythonTool(
            dir.filePath("wl-copy"),
            "import sys\nsys.stdin.buffer.read()\nopen(r'" + copied.toUtf8() + "', 'w').close()\n");
        tools.hyprctl = writePythonTool(
            dir.filePath("hyprctl"),
            "open(r'" + pasted.toUtf8() + "', 'w').close()\n");
        tools.forceHyprlandPaste = true;
        QVERIFY(!tools.wlCopy.isEmpty());
        QVERIFY(!tools.hyprctl.isEmpty());

        Pipeline pipeline(tools);
        bool done = false;
        pipeline.deliverText(QStringLiteral("hello"), true, [&done]() { done = true; });
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(copied), 3000);
        pipeline.cancel();
        QTest::qWait(150);
        QVERIFY(!done);
        QVERIFY(!QFile::exists(pasted));
    }

    void workerPeerClosedErrorStillDeliversReply() {
        QTemporaryDir dir;
        const QString wav = dir.filePath(QStringLiteral("clip.wav"));
        QVERIFY(write(wav, fakeWavBytes()));
        const QString sockPath = makeTestPipeName(dir, QStringLiteral("vox-agy.sock"));
        const QString directMarker = dir.filePath(QStringLiteral("direct-called"));

        QLocalServer server;
        QVERIFY(server.listen(sockPath));
        connect(&server, &QLocalServer::newConnection, &server, [&server]() {
            while (QLocalSocket *client = server.nextPendingConnection()) {
                connect(client, &QLocalSocket::readyRead, client, [client]() {
                    if (!client->readAll().contains('\n'))
                        return;
                    client->write("{\"ok\":true,\"text\":\"from warm worker\"}\n");
                    client->flush();
                    client->disconnectFromServer();
                });
                connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
            }
        });

        ToolPaths tools;
        tools.workerSocketPath = sockPath;
        tools.workerRuntimeDir = dir.path();
        tools.ffmpeg.clear();
        tools.agy = writePythonTool(
            dir.filePath(QStringLiteral("agy")),
            "import sys\nopen(r'" + directMarker.toUtf8() + "', 'w').close()\nsys.exit(1)\n");
        QVERIFY(!tools.agy.isEmpty());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("agy");
        cfg.postProcessBackend = QStringLiteral("none");
        pipeline.runAudioPipeline(wav, cfg, QStringLiteral("clean"), QStringLiteral("en"), false, 500);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 3000);

        const PipelineResult res = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(res.ok, qPrintable(res.error));
        QCOMPARE(res.finalText, QStringLiteral("from warm worker"));
        QVERIFY(!QFile::exists(directMarker));
    }

    void parseCodexUsageFullCacheHit() {
        const TokenUsage usage = Pipeline::parseCodexUsage(
            "{\"usage\":{\"input_tokens\":1000,\"cached_input_tokens\":1000,\"output_tokens\":25}}\n",
            {}, QStringLiteral("o3"));
        QCOMPARE(usage.inputTokens, 1000);
        QCOMPARE(usage.textInputTokens, 0);
        QCOMPARE(usage.outputTokens, 25);
        QCOMPARE(usage.totalTokens, 1025);
    }

    void isRecordingProcessAliveChecksCmdline() {
        QProcess proc;
#ifdef Q_OS_WIN
        const QString actualWav = QStringLiteral("C:/tmp/actual-vox-test.wav");
        const QString otherWav = QStringLiteral("C:/tmp/other-vox-test.wav");
        proc.start(QStringLiteral("python"),
                   {QStringLiteral("-c"), QStringLiteral("import time; time.sleep(10)"), actualWav});
#else
        const QString actualWav = QStringLiteral("/tmp/actual-vox-test.wav");
        const QString otherWav = QStringLiteral("/tmp/other-vox-test.wav");
        proc.start(QStringLiteral("sh"), {QStringLiteral("-c"), QStringLiteral("sleep 10; true"), QStringLiteral("sh"),
                                          actualWav});
#endif
        QVERIFY(proc.waitForStarted(2000));

        RecordingState mismatch;
        mismatch.pid = proc.processId();
        mismatch.wavPath = otherWav;
        QVERIFY(Pipeline::isProcessAlive(mismatch.pid));
        QVERIFY(!Pipeline::isRecordingProcessAlive(mismatch));

        RecordingState match = mismatch;
        match.wavPath = actualWav;
        QTRY_VERIFY_WITH_TIMEOUT(Pipeline::isRecordingProcessAlive(match), 2000);

        proc.kill();
        proc.waitForFinished(2000);
    }

    void storePersistsGlowAndGeminiSettings() {
        QTemporaryDir dir;
        Store store(dir.path() + QStringLiteral("/cfg"), dir.path() + QStringLiteral("/data"),
                    dir.path() + QStringLiteral("/run"));

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("gemini");
        cfg.postProcessBackend = QStringLiteral("gemini");
        cfg.geminiApiKey = QStringLiteral("AIzaSyTestKey123");
        cfg.geminiModel = QStringLiteral("gemini-2.5-pro");
        cfg.glowInset = 8.0;
        cfg.glowTopMargin = 32;
        cfg.glowBottomMargin = 76;
        cfg.glowCornerRadius = 30.0;
        cfg.glowBorderScale = 0.50;
        cfg.glowOrbitSpeed = 0.45;
        cfg.glowFadeMs = 1350;

        QString err;
        QVERIFY2(store.saveConfig(cfg, &err), qPrintable(err));

#ifdef Q_OS_WIN
        QFile rawCfg(store.configPath());
        QVERIFY(rawCfg.open(QIODevice::ReadOnly));
        const QByteArray rawBytes = rawCfg.readAll();
        QVERIFY(rawBytes.contains("dpapi:"));
        QVERIFY(!rawBytes.contains("AIzaSyTestKey123"));
#else
        const QFileDevice::Permissions perms = QFileInfo(store.configPath()).permissions();
        QVERIFY((perms & (QFileDevice::ReadGroup | QFileDevice::WriteGroup | QFileDevice::ReadOther
                          | QFileDevice::WriteOther))
                == 0);
#endif

        const AppConfig loaded = store.loadConfig();
        QCOMPARE(loaded.transcriptionBackend, QStringLiteral("gemini"));
        QCOMPARE(loaded.postProcessBackend, QStringLiteral("gemini"));
        QCOMPARE(loaded.geminiApiKey, QStringLiteral("AIzaSyTestKey123"));
        QCOMPARE(loaded.geminiModel, QStringLiteral("gemini-2.5-pro"));
        QCOMPARE(loaded.glowInset, 8.0);
        QCOMPARE(loaded.glowTopMargin, 32);
        QCOMPARE(loaded.glowBottomMargin, 76);
        QCOMPARE(loaded.glowCornerRadius, 30.0);
        QCOMPARE(loaded.glowBorderScale, 0.50);
        QCOMPARE(loaded.glowOrbitSpeed, 0.45);
        QCOMPARE(loaded.glowFadeMs, 1350);
    }

    void filterAndSortOpenAiVoiceModelsPrioritizesStt() {
        QCOMPARE(Pipeline::openAiModelsEndpointFromBase(QStringLiteral("https://api.openai.com/v1/audio/transcriptions"))
                     .toString(),
                 QStringLiteral("https://api.openai.com/v1/models"));
        QCOMPARE(Pipeline::openAiModelsEndpointFromBase(QStringLiteral("https://proxy.example/v1/audio/translations/"))
                     .toString(),
                 QStringLiteral("https://proxy.example/v1/models"));

        const QJsonDocument doc = QJsonDocument::fromJson(
            R"({"data":[
                {"id":"gpt-4o"},
                {"id":"tts-1"},
                {"id":"gpt-4o-mini-tts"},
                {"id":"gpt-live-transcribe"},
                {"id":"gpt-realtime-whisper"},
                {"id":"gpt-audio"},
                {"id":"gpt-audio-mini"},
                {"id":"gpt-4o-audio-preview"},
                {"id":"gpt-4o-transcribe-diarize"},
                {"id":"whisper-1"},
                {"id":"gpt-4o-mini-transcribe-2025-03-20"},
                {"id":"gpt-4o-mini-transcribe-2025-12-15"},
                {"id":"gpt-4o-mini-transcribe"},
                {"id":"gpt-4o-transcribe"},
                {"id":"gpt-transcribe"}
            ]})");
        const QStringList models = Pipeline::filterAndSortOpenAiVoiceModels(doc, QStringLiteral("whisper-1"));
        QCOMPARE(models,
                 QStringList({QStringLiteral("gpt-transcribe"), QStringLiteral("gpt-4o-transcribe"),
                              QStringLiteral("gpt-4o-mini-transcribe"), QStringLiteral("whisper-1"),
                              QStringLiteral("gpt-4o-transcribe-diarize")}));
        QVERIFY(!models.contains(QStringLiteral("gpt-4o-mini-transcribe-2025-03-20")));
        QVERIFY(!models.contains(QStringLiteral("gpt-4o-mini-transcribe-2025-12-15")));
        QVERIFY(!models.contains(QStringLiteral("gpt-live-transcribe")));
        QVERIFY(!models.contains(QStringLiteral("gpt-realtime-whisper")));
        QVERIFY(!models.contains(QStringLiteral("gpt-audio")));
        QVERIFY(!models.contains(QStringLiteral("gpt-audio-mini")));
        QVERIFY(!models.contains(QStringLiteral("gpt-4o-audio-preview")));
        QVERIFY(!models.contains(QStringLiteral("tts-1")));
        QVERIFY(!models.contains(QStringLiteral("gpt-4o-mini-tts")));
        QVERIFY(!models.contains(QStringLiteral("gpt-4o")));

        // Newer versioned STT model (gpt-5-transcribe) ranks #2 behind gpt-transcribe and displaces gpt-4o-transcribe;
        // 3+ dated-only snapshots keep the 2 latest; stt/asr family is capped at 2; currentModel is preserved at front.
        const QJsonDocument nextGenDoc = QJsonDocument::fromJson(
            R"({"data":[
                {"id":"gpt-transcribe"},
                {"id":"gpt-4o-transcribe"},
                {"id":"gpt-5-transcribe"},
                {"id":"gpt-4o-mini-transcribe-2025-01-01"},
                {"id":"gpt-4o-mini-transcribe-2025-06-15"},
                {"id":"gpt-4o-mini-transcribe-2026-02-01"},
                {"id":"whisper-1"},
                {"id":"gpt-4o-transcribe-diarize"},
                {"id":"custom-stt-v1"},
                {"id":"custom-stt-v2"},
                {"id":"custom-stt-v10"}
            ]})");
        const QStringList nextGenModels =
            Pipeline::filterAndSortOpenAiVoiceModels(nextGenDoc, QStringLiteral("gpt-4o-transcribe"));
        QCOMPARE(nextGenModels,
                 QStringList({QStringLiteral("gpt-4o-transcribe"), QStringLiteral("gpt-transcribe"),
                              QStringLiteral("gpt-5-transcribe"), QStringLiteral("gpt-4o-mini-transcribe-2026-02-01"),
                              QStringLiteral("gpt-4o-mini-transcribe-2025-06-15"), QStringLiteral("whisper-1"),
                              QStringLiteral("gpt-4o-transcribe-diarize"), QStringLiteral("custom-stt-v10"),
                              QStringLiteral("custom-stt-v2")}));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("openai"), QStringLiteral("gpt-transcribe"))
                    .contains(QStringLiteral("$0.0045/min")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("openai"), QStringLiteral("gpt-4o-mini-transcribe"))
                    .contains(QStringLiteral("$3.00/1M audio in")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("openai"), QStringLiteral("gpt-4o-transcribe"))
                    .contains(QStringLiteral("$6.00/1M audio in")));

        // Custom proxy with non-standard model IDs falls back to returning all models.
        const QJsonDocument customDoc = QJsonDocument::fromJson(R"({"data":[{"id":"my-model-v2"},{"id":"b-model"}]})");
        const QStringList customModels = Pipeline::filterAndSortOpenAiVoiceModels(customDoc);
        QCOMPARE(customModels, QStringList({QStringLiteral("b-model"), QStringLiteral("my-model-v2")}));
    }

    void filterAndSortGeminiModelsPrioritizesFlash() {
        const QJsonDocument doc = QJsonDocument::fromJson(
            R"({"models":[
                {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]},
                {"name":"models/gemini-pro-latest","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-pro","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.1-pro-preview","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4-argon","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4-carbon","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4-neon","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4-hydrogen-low","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4-hydrogen","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-flash-latest","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.8-flash-001","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.8-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.7-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.6-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-flash-preview-05-20","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3-flash-preview","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-flash-lite-latest","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-flash-lite","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.1-flash-lite-preview","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.1-flash-lite","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-flash-lite","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-transcribe","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-flash-preview-tts","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-flash-image","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-nano-banana-3","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-omni-1.2-flash","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-robotics-er-2-preview","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.5-computer-use-preview-10-2025","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.1-pro-preview-customtools","supportedGenerationMethods":["generateContent"]},
                {"name":"models/imagen-3.0-generate-002","supportedGenerationMethods":["predict"]}
            ]})");
        const QStringList models = Pipeline::filterAndSortGeminiModels(doc);
        QCOMPARE(models,
                 QStringList({QStringLiteral("gemini-3.5-transcribe"),
                              QStringLiteral("gemini-3.5-flash-lite"),
                              QStringLiteral("gemini-3.1-flash-lite"),
                              QStringLiteral("gemini-3.8-flash"),
                              QStringLiteral("gemini-3.8-flash-001"),
                              QStringLiteral("gemini-4-hydrogen"),
                              QStringLiteral("gemini-4-hydrogen-low")}));

        // Verify gemini-4.* minor versions stay in family 3, dated previews collapse cleanly, -pro boundary does not
        // drop -production, currentModel is preserved when excluded, and -latest/-preview/other fallbacks work.
        const QJsonDocument edgeDoc = QJsonDocument::fromJson(
            R"({"models":[
                {"name":"models/gemini-2.5-pro","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-flash-production","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.5-flash-production-preview-05-20","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-flash-lite-latest","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-3.1-transcribe-preview","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4.1-carbon","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4.1-neon","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-4.1-hydrogen","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-2.0-experimental","supportedGenerationMethods":["generateContent"]},
                {"name":"models/gemini-1.5-experimental","supportedGenerationMethods":["generateContent"]}
            ]})");
        const QStringList edgeModels =
            Pipeline::filterAndSortGeminiModels(edgeDoc, QStringLiteral("gemini-2.5-pro"));
        QCOMPARE(edgeModels,
                 QStringList({QStringLiteral("gemini-2.5-pro"),
                              QStringLiteral("gemini-3.1-transcribe-preview"),
                              QStringLiteral("gemini-flash-lite-latest"),
                              QStringLiteral("gemini-3.5-flash-production"),
                              QStringLiteral("gemini-4.1-hydrogen"),
                              QStringLiteral("gemini-4.1-neon"),
                              QStringLiteral("gemini-2.0-experimental"),
                              QStringLiteral("gemini-1.5-experimental")}));

        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("gemini-3.5-transcribe"))
                    .contains(QStringLiteral("$2.00")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("gemini-2.5-flash"))
                    .contains(QStringLiteral("$1.00/1M audio in")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("gemini-2.5-flash"), false)
                    .contains(QStringLiteral("$0.30/1M text in")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("gemini-3.1-flash-lite"), false)
                    .contains(QStringLiteral("$0.25/1M text in")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("gemini-4-hydrogen"))
                    .contains(QStringLiteral("$1.50")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("openai"), QStringLiteral("gpt-4o-mini-transcribe"))
                    .contains(QStringLiteral("$3.00/1M audio in")));
        QVERIFY(Pipeline::modelPriceHint(QStringLiteral("gemini"), QStringLiteral("custom-unknown-model")).isEmpty());
    }

    void pipelineGeminiCombinedAndStage2AndUsage() {
        QTemporaryDir dir;
        const QString wav = dir.filePath(QStringLiteral("clip.wav"));
        QVERIFY(write(wav, fakeWavBytes()));

        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost, 0));

        QList<QByteArray> capturedRequests;
        connect(&server, &QTcpServer::newConnection, &server, [&]() {
            while (QTcpSocket *sock = server.nextPendingConnection()) {
                struct HttpReqState {
                    QByteArray buf;
                    bool responded = false;
                };
                auto state = std::make_shared<HttpReqState>();
                connect(sock, &QTcpSocket::readyRead, sock, [&, sock, state]() {
                    if (state->responded)
                        return;
                    state->buf.append(sock->readAll());
                    const qsizetype hdrEnd = state->buf.indexOf("\r\n\r\n");
                    if (hdrEnd < 0)
                        return;
                    const QByteArray hdrs = state->buf.left(hdrEnd);
                    int contentLen = 0;
                    for (const QByteArray &line : hdrs.split('\n')) {
                        if (line.toLower().startsWith("content-length:"))
                            contentLen = line.mid(15).trimmed().toInt();
                    }
                    if (state->buf.size() < hdrEnd + 4 + contentLen)
                        return;
                    state->responded = true;
                    capturedRequests.append(state->buf);

                    const bool isAudio = state->buf.contains("\"inlineData\"");
                    const QByteArray jsonBody = isAudio
                        ? QByteArray(R"({"candidates":[{"content":{"parts":[{"text":"Raw spoken text."}]}}],"usageMetadata":{"promptTokenCount":120,"candidatesTokenCount":12,"totalTokenCount":132,"promptTokensDetails":[{"modality":"AUDIO","tokenCount":90},{"modality":"TEXT","tokenCount":30}]}})")
                        : QByteArray(R"({"candidates":[{"content":{"parts":[{"text":"Polished Gemini text."}]}}],"usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":8,"totalTokenCount":48}})");

                    const QByteArray httpResp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                                                + QByteArray::number(jsonBody.size()) + "\r\nConnection: close\r\n\r\n"
                                                + jsonBody;
                    sock->write(httpResp);
                    sock->flush();
                    sock->disconnectFromHost();
                });
                connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
            }
        });

        ToolPaths tools;
        tools.ffmpeg.clear();
        tools.geminiBaseUrl = QStringLiteral("http://127.0.0.1:%1/v1beta").arg(server.serverPort());

        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("gemini");
        cfg.postProcessBackend = QStringLiteral("gemini");
        cfg.geminiApiKey = QStringLiteral("AIzaUnitTestKey");
        cfg.geminiModel = QStringLiteral("gemini-2.5-flash");

        pipeline.runAudioPipeline(wav, cfg, QStringLiteral("clean"), QStringLiteral("en"), false, 2000);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);

        const PipelineResult res = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY2(res.ok, qPrintable(res.error));
        QCOMPARE(res.rawText, QStringLiteral("Raw spoken text."));
        QCOMPARE(res.finalText, QStringLiteral("Polished Gemini text."));
        QCOMPARE(res.usages.size(), 2);
        QCOMPARE(res.usages[0].backend, QStringLiteral("gemini"));
        QCOMPARE(res.usages[0].audioInputTokens, 90);
        QCOMPARE(res.usages[0].textInputTokens, 30);
        QCOMPARE(res.usages[0].outputTokens, 12);
        QCOMPARE(res.usages[1].totalTokens, 48);
        QCOMPARE(capturedRequests.size(), 2);
        QVERIFY2(capturedRequests[0].toLower().contains("x-goog-api-key: aizaunittestkey"),
                 capturedRequests[0].left(500).constData());
        QVERIFY(capturedRequests[0].contains("\"audio/wav\""));
    }

    void pipelineRejectsSilentWavAndPromptEchoHallucination() {
        QTemporaryDir dir;
        auto makePcmWav = [](const QByteArray &pcm) {
            QByteArray wav = fakeWavBytes().left(44);
            const quint32 dataSize = static_cast<quint32>(pcm.size());
            const quint32 riffSize = 36 + dataSize;
            qToLittleEndian<quint32>(riffSize, reinterpret_cast<uchar *>(wav.data() + 4));
            qToLittleEndian<quint32>(dataSize, reinterpret_cast<uchar *>(wav.data() + 40));
            wav.append(pcm);
            return wav;
        };

        const QString silentWav = dir.filePath(QStringLiteral("silent.wav"));
        QVERIFY(write(silentWav, makePcmWav(QByteArray(3200, '\0'))));
        const double silentRms = Pipeline::wavPeakWindowRms(silentWav, 100);
        QVERIFY(silentRms >= 0.0 && silentRms < 85.0);

        QByteArray lowNoisePcm;
        lowNoisePcm.reserve(3200);
        for (int i = 0; i < 1600; ++i) {
            const qint16 sample = (i % 2 == 0) ? 20 : -20;
            char le[2];
            qToLittleEndian<qint16>(sample, reinterpret_cast<uchar *>(le));
            lowNoisePcm.append(le, 2);
        }
        const QString lowNoiseWav = dir.filePath(QStringLiteral("low_noise.wav"));
        QVERIFY(write(lowNoiseWav, makePcmWav(lowNoisePcm)));
        const double lowNoiseRms = Pipeline::wavPeakWindowRms(lowNoiseWav, 100);
        QVERIFY(lowNoiseRms >= 0.0 && lowNoiseRms < 85.0);

        const QString spokenWav = dir.filePath(QStringLiteral("spoken.wav"));
        QVERIFY(write(spokenWav, fakeWavBytes()));
        QVERIFY(Pipeline::wavPeakWindowRms(spokenWav, 100) > 500.0);

        const QStringList hints = {QStringLiteral("Omarchy"), QStringLiteral("Superwhisper"),
                                   QStringLiteral("Antigravity"), QStringLiteral("Hyprland"),
                                   QStringLiteral("Codex")};
        QVERIFY(Pipeline::isLikelyPromptEcho(QStringLiteral("Omarchy, Superwhisper, Antigravity, Hyprland, Codex."),
                                             hints));
        QVERIFY(Pipeline::isLikelyPromptEcho(QStringLiteral("Omarchy, Superwhisper, Antigravity"), hints));
        QVERIFY(!Pipeline::isLikelyPromptEcho(QStringLiteral("Check Omarchy and Hyprland"), hints));
        QVERIFY(!Pipeline::isLikelyPromptEcho(QStringLiteral("Omarchy"), hints));

        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost, 0));
        int requestCount = 0;
        connect(&server, &QTcpServer::newConnection, &server, [&]() {
            while (QTcpSocket *sock = server.nextPendingConnection()) {
                struct ReqState {
                    QByteArray buf;
                    bool responded = false;
                };
                auto state = std::make_shared<ReqState>();
                connect(sock, &QTcpSocket::readyRead, sock, [&, sock, state]() {
                    if (state->responded)
                        return;
                    state->buf.append(sock->readAll());
                    const qsizetype hdrEnd = state->buf.indexOf("\r\n\r\n");
                    if (hdrEnd < 0)
                        return;
                    const QByteArray hdrs = state->buf.left(hdrEnd);
                    int contentLen = 0;
                    for (const QByteArray &line : hdrs.split('\n')) {
                        if (line.toLower().startsWith("content-length:"))
                            contentLen = line.mid(15).trimmed().toInt();
                    }
                    if (state->buf.size() < hdrEnd + 4 + contentLen)
                        return;
                    state->responded = true;
                    ++requestCount;
                    const QByteArray jsonBody(R"({"text":"Omarchy, Superwhisper, Antigravity, Hyprland, Codex."})");
                    const QByteArray httpResp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                                                + QByteArray::number(jsonBody.size()) + "\r\nConnection: close\r\n\r\n"
                                                + jsonBody;
                    sock->write(httpResp);
                    sock->flush();
                    sock->disconnectFromHost();
                });
                connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
            }
        });

        ToolPaths tools;
        tools.ffmpeg.clear();
        Pipeline pipeline(tools);
        QSignalSpy finishedSpy(&pipeline, &Pipeline::finished);

        AppConfig cfg = Store::defaultConfig();
        cfg.transcriptionBackend = QStringLiteral("openai");
        cfg.postProcessBackend = QStringLiteral("none");
        cfg.openaiApiKey = QStringLiteral("sk-unit-test");
        cfg.openaiModel = QStringLiteral("gpt-4o-mini-transcribe");
        cfg.openaiBaseUrl = QStringLiteral("http://127.0.0.1:%1/v1/audio/transcriptions").arg(server.serverPort());
        cfg.vocabularyTerms = hints;
        cfg.replacements.clear();

        // 1. Silent WAV must fail immediately before contacting OpenAI.
        pipeline.runAudioPipeline(silentWav, cfg, QStringLiteral("clean"), QStringLiteral("en"), false, 500);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 2000);
        const PipelineResult silentRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY(!silentRes.ok);
        QCOMPARE(silentRes.error, QStringLiteral("No speech detected in recording."));
        QCOMPARE(requestCount, 0);

        // 2. Non-silent WAV whose transcription merely echoes the prompt hints is also rejected.
        finishedSpy.clear();
        pipeline.runAudioPipeline(spokenWav, cfg, QStringLiteral("clean"), QStringLiteral("en"), false, 500);
        QTRY_COMPARE_WITH_TIMEOUT(finishedSpy.count(), 1, 5000);
        const PipelineResult echoRes = finishedSpy.at(0).at(0).value<PipelineResult>();
        QVERIFY(!echoRes.ok);
        QCOMPARE(echoRes.error, QStringLiteral("No speech detected in recording."));
        QCOMPARE(requestCount, 1);
    }

    void storeProtectsSecretsWithDpapiAndAcceptsPlaintextFallback() {
        QTemporaryDir dir;
        Store store(dir.path() + QStringLiteral("/cfg"), dir.path() + QStringLiteral("/data"),
                    dir.path() + QStringLiteral("/run"));

        // Plaintext keys written manually in config.json must still load cleanly.
        QVERIFY(QDir().mkpath(store.configDir()));
        QVERIFY(write(store.configPath(),
                      R"({"openaiApiKey":"sk-legacy-plain","geminiApiKey":"AIza-legacy-plain"})"));
        const AppConfig legacy = store.loadConfig();
        QCOMPARE(legacy.openaiApiKey, QStringLiteral("sk-legacy-plain"));
        QCOMPARE(legacy.geminiApiKey, QStringLiteral("AIza-legacy-plain"));

        QVERIFY(store.saveConfig(legacy));
#ifdef Q_OS_WIN
        QFile rawCfg(store.configPath());
        QVERIFY(rawCfg.open(QIODevice::ReadOnly));
        const QByteArray rawBytes = rawCfg.readAll();
        QVERIFY(rawBytes.contains("dpapi:"));
        QVERIFY(!rawBytes.contains("sk-legacy-plain"));
        QVERIFY(!rawBytes.contains("AIza-legacy-plain"));
#endif
        const AppConfig decrypted = store.loadConfig();
        QCOMPARE(decrypted.openaiApiKey, QStringLiteral("sk-legacy-plain"));
        QCOMPARE(decrypted.geminiApiKey, QStringLiteral("AIza-legacy-plain"));
    }

    void storeGeneratesIsolatedNamedPipesPerRuntimeDir() {
        QTemporaryDir dir1;
        QTemporaryDir dir2;
        Store s1(dir1.path() + "/c", dir1.path() + "/d", dir1.path() + "/r1");
        Store s2(dir2.path() + "/c", dir2.path() + "/d", dir2.path() + "/r2");
        Store s1Dup(dir1.path() + "/c", dir1.path() + "/d", dir1.path() + "/r1");

        QCOMPARE(s1.socketPath(), s1Dup.socketPath());
        QCOMPARE(s1.workerSocketPath(), s1Dup.workerSocketPath());
        QCOMPARE(s1.glowSocketPath(), s1Dup.glowSocketPath());
        QVERIFY(s1.socketPath() != s2.socketPath());
        QVERIFY(s1.workerSocketPath() != s2.workerSocketPath());
        QVERIFY(s1.glowSocketPath() != s2.glowSocketPath());
#ifdef Q_OS_WIN
        QVERIFY(!s1.socketPath().contains('/'));
        QVERIFY(!s1.socketPath().contains('\\'));
        QVERIFY(s1.workerLockPath().endsWith(QStringLiteral("vox-agy.lock")));
        QVERIFY(s1.glowDesiredPath().endsWith(QStringLiteral("vox-glow.desired")));
#endif
    }

    void storePersistsPttKeyAndLaunchAtStartup() {
        QTemporaryDir dir;
        Store store(dir.path() + "/cfg", dir.path() + "/data", dir.path() + "/run");
        AppConfig cfg = Store::defaultConfig();
        QCOMPARE(cfg.pttKey, QStringLiteral("rwin"));
        QCOMPARE(cfg.pttKey2, QStringLiteral("none"));
        QCOMPARE(cfg.toggleHotkey, QStringLiteral("ctrl+alt+space"));
        QCOMPARE(cfg.openHotkey, QStringLiteral("win+alt+v"));
        QCOMPARE(cfg.launchAtStartup, false);

        cfg.pttKey = QStringLiteral("apps");
        cfg.pttKey2 = QStringLiteral("mouse4");
        cfg.toggleHotkey = QStringLiteral("alt+shift+space");
        cfg.openHotkey = QStringLiteral("ctrl+alt+v");
        cfg.launchAtStartup = true;
        QVERIFY(store.saveConfig(cfg));

        const AppConfig reloaded = store.loadConfig();
        QCOMPARE(reloaded.pttKey, QStringLiteral("apps"));
        QCOMPARE(reloaded.pttKey2, QStringLiteral("mouse4"));
        QCOMPARE(reloaded.toggleHotkey, QStringLiteral("alt+shift+space"));
        QCOMPARE(reloaded.openHotkey, QStringLiteral("ctrl+alt+v"));
        QCOMPARE(reloaded.launchAtStartup, true);

        QCOMPARE(Store::normalizeHotkeyCombo(QStringLiteral("Super+Shift+D"), QString()), QStringLiteral("win+shift+d"));
        QCOMPARE(Store::normalizeHotkeyCombo(QStringLiteral("disabled"), QString()), QStringLiteral("none"));
        QVERIFY(Store::normalizeHotkeyCombo(QStringLiteral("a"), QString()).isEmpty());
        QCOMPARE(Store::formatHotkeyDisplay(QStringLiteral("ctrl+alt+space"), true), QStringLiteral("Ctrl+Alt+Space"));
        QCOMPARE(Store::formatHotkeyDisplay(QStringLiteral("win+alt+v"), false), QStringLiteral("Super+Alt+V"));
    }

#ifdef Q_OS_WIN
    void winHotkeysMapsVirtualKeys() {
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("rwin")), 0x5Cu);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("apps")), 0x5Du);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("rctrl")), 0xA3u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("ralt")), 0xA5u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("capslock")), 0x14u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("mouse3")), 0x04u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("mouse4")), 0x05u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("mouse5")), 0x06u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("f13")), 0x7Cu);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("f24")), 0x87u);
        QCOMPARE(WinHotkeys::virtualKeyForName(QStringLiteral("none")), 0u);
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("rwin")), QStringLiteral("Right Win"));
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("apps")), QStringLiteral("Menu / Apps"));
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("capslock")), QStringLiteral("Caps Lock"));
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("mouse3")), QStringLiteral("Mouse 3 (Middle)"));
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("mouse4")), QStringLiteral("Mouse 4 (Back)"));
        QCOMPARE(WinHotkeys::displayLabelForKey(QStringLiteral("mouse5")), QStringLiteral("Mouse 5 (Forward)"));
        QVERIFY(WinHotkeys::isMouseButtonKey(QStringLiteral("mouse4")));
        QVERIFY(!WinHotkeys::isMouseButtonKey(QStringLiteral("capslock")));

        unsigned int mods = 0;
        unsigned int vk = 0;
        QVERIFY(WinHotkeys::parseHotkeyCombo(QStringLiteral("ctrl+alt+space"), &mods, &vk));
        QCOMPARE(vk, 0x20u);
        QVERIFY(!WinHotkeys::parseHotkeyCombo(QStringLiteral("none"), &mods, &vk));
    }
#endif

    void pipelineDetectsTerminalWindowClasses() {
        QVERIFY(Pipeline::isTerminalWindowClass(QStringLiteral("CASCADIA_HOSTING_WINDOW_CLASS")));
        QVERIFY(Pipeline::isTerminalWindowClass(QStringLiteral("ConsoleWindowClass")));
        QVERIFY(Pipeline::isTerminalWindowClass(QStringLiteral("Alacritty")));
        QVERIFY(Pipeline::isTerminalWindowClass(QStringLiteral("mintty")));
        QVERIFY(Pipeline::isTerminalWindowClass(QStringLiteral("Qt680QWindowIcon"),
                                                QStringLiteral("WindowsTerminal.exe")));
        QVERIFY(!Pipeline::isTerminalWindowClass(QStringLiteral("Notepad"), QStringLiteral("notepad.exe")));
    }

    void settingsGlowControlsFitHalfScreenWidth() {
        QTemporaryDir dir;
        Translator translator(dir.path() + QStringLiteral("/language"));
        QCoreApplication::installTranslator(&translator);
        Theme theme(dir.path());

        Store store(dir.path() + QStringLiteral("/cfg"), dir.path() + QStringLiteral("/data"),
                    dir.path() + QStringLiteral("/run"));
        Backend backend(store);

        QQmlApplicationEngine engine;
        QStringList warnings;
        connect(&engine, &QQmlEngine::warnings, this, [&](const QList<QQmlError> &errors) {
            for (const auto &error : errors)
                warnings << error.toString();
        });
        engine.rootContext()->setContextProperty(QStringLiteral("translator"), &translator);
        engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
        engine.rootContext()->setContextProperty(QStringLiteral("backend"), &backend);
        engine.load(QUrl(QStringLiteral("qrc:/Main.qml")));
        QVERIFY(!engine.rootObjects().isEmpty());

        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        QVERIFY(window);
        window->resize(760, 1080);
        QVERIFY(QTest::qWaitForWindowExposed(window));
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));

        window->setProperty("section", 3);
        window->setProperty("showGlowCustom", true);
        backend.setGlowPreviewActive(true);
        QTest::qWait(80);

        auto *behaviorCard = item(window->contentItem(), QStringLiteral("behaviorCard"));
        QVERIFY(behaviorCard);
        const qreal cardWidth = behaviorCard->width();
        QVERIFY(cardWidth > 0.0);

        const QStringList checkNames = {
            QStringLiteral("glowIntensitySlider"),
            QStringLiteral("customizeGlowButton"),
            QStringLiteral("glowPreviewSwitch"),
            QStringLiteral("previewListeningButton"),
            QStringLiteral("previewTranscribingButton"),
            QStringLiteral("previewDoneButton"),
            QStringLiteral("glowInsetSlider"),
            QStringLiteral("glowTopMarginSlider"),
            QStringLiteral("glowBottomMarginSlider"),
            QStringLiteral("glowFadeSlider"),
            QStringLiteral("resetGlowDefaultsButton"),
        };
        for (const QString &name : checkNames) {
            auto *ctrl = item(window->contentItem(), name);
            QVERIFY2(ctrl, qPrintable(QStringLiteral("Missing item: ") + name));
            QVERIFY2(ctrl->isVisible(), qPrintable(QStringLiteral("Not visible: ") + name));
            const QPointF topLeft = ctrl->mapToItem(behaviorCard, QPointF(0.0, 0.0));
            const QPointF bottomRight = ctrl->mapToItem(behaviorCard, QPointF(ctrl->width(), ctrl->height()));
            QVERIFY2(topLeft.x() >= -1.0 && bottomRight.x() <= cardWidth + 1.0,
                     qPrintable(QStringLiteral("Horizontal overflow for %1: left=%2 right=%3 cardWidth=%4")
                                    .arg(name)
                                    .arg(topLeft.x())
                                    .arg(bottomRight.x())
                                    .arg(cardWidth)));
        }

        auto *top = item(window->contentItem(), QStringLiteral("glowTopMarginSlider"));
        auto *bottom = item(window->contentItem(), QStringLiteral("glowBottomMarginSlider"));
        QCOMPARE(top->property("value").toInt(), 0);
        QCOMPARE(bottom->property("value").toInt(), 0);
        backend.setGlowMargins(32, 76);
        QTRY_COMPARE(top->property("value").toInt(), 32);
        QTRY_COMPARE(bottom->property("value").toInt(), 76);
        top->forceActiveFocus();
        QTest::keyClick(window, Qt::Key_Right);
        QTRY_COMPARE(store.loadConfig().glowTopMargin, 33);
        QCOMPARE(store.loadConfig().glowBottomMargin, 76);
        bottom->forceActiveFocus();
        QTest::keyClick(window, Qt::Key_Left);
        QTRY_COMPARE(store.loadConfig().glowBottomMargin, 75);
        QCOMPARE(store.loadConfig().glowTopMargin, 33);
        QCOMPARE(backend.glowInset(), 12.0);
        backend.resetGlowDefaults();
        QTRY_COMPARE(top->property("value").toInt(), 0);
        QTRY_COMPARE(bottom->property("value").toInt(), 0);

        // Verify real mouse clicks and Binding stay in sync across user clicks and programmatic toggles.
        auto *previewSwitch = item(window->contentItem(), QStringLiteral("glowPreviewSwitch"));
        QVERIFY(previewSwitch);
        QCOMPARE(previewSwitch->property("checked").toBool(), true);
        const QPoint switchCenter =
            previewSwitch->mapToScene(QPointF(previewSwitch->width() * 0.5, previewSwitch->height() * 0.5)).toPoint();
        QVERIFY2(switchCenter.y() < window->height(),
                 qPrintable(QStringLiteral("glowPreviewSwitch offscreen y=%1").arg(switchCenter.y())));

        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, switchCenter);
        QTRY_COMPARE(backend.glowPreviewActive(), false);
        QCOMPARE(previewSwitch->property("checked").toBool(), false);

        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, switchCenter);
        QTRY_COMPARE(backend.glowPreviewActive(), true);
        QCOMPARE(previewSwitch->property("checked").toBool(), true);

        auto *transcribingBtn = item(window->contentItem(), QStringLiteral("previewTranscribingButton"));
        QVERIFY(transcribingBtn);
        QTRY_VERIFY(transcribingBtn->isVisible() && transcribingBtn->width() > 0 && transcribingBtn->height() > 0);
        QTest::qWait(40);
        const QPoint btnCenter =
            transcribingBtn->mapToScene(QPointF(transcribingBtn->width() * 0.5, transcribingBtn->height() * 0.5))
                .toPoint();
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, btnCenter);
        QTRY_COMPARE(backend.glowPreviewPhase(), QStringLiteral("transcribing"));

        backend.setGlowPreviewActive(false);
        QTRY_COMPARE(previewSwitch->property("checked").toBool(), false);
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, switchCenter);
        QTRY_COMPARE(backend.glowPreviewActive(), true);
        QCOMPARE(previewSwitch->property("checked").toBool(), true);

        // Disabling borderGlow turns off preview glow and keeps borderGlowSwitch synced via Binding.
        auto *borderSwitch = item(window->contentItem(), QStringLiteral("borderGlowSwitch"));
        QVERIFY(borderSwitch);
        QCOMPARE(borderSwitch->property("checked").toBool(), true);
        backend.setBorderGlow(false);
        QTRY_COMPARE(previewSwitch->property("checked").toBool(), false);
        QTRY_COMPARE(borderSwitch->property("checked").toBool(), false);
        backend.setBorderGlow(true);
        QTRY_COMPARE(borderSwitch->property("checked").toBool(), true);

        // Verify backend model/probe/price-hint controls fit cleanly in half-screen width and update reactively.
        backend.setTranscriptionBackend(QStringLiteral("openai"));
        backend.setOpenaiModel(QStringLiteral("gpt-4o-mini-transcribe"));
        QTest::qWait(40);
        for (const QString &name : {QStringLiteral("openaiModelCombo"), QStringLiteral("probeOpenaiButton"),
                                    QStringLiteral("openaiPriceHintLabel")}) {
            auto *ctrl = item(window->contentItem(), name);
            QVERIFY2(ctrl, qPrintable(QStringLiteral("Missing item: ") + name));
            QVERIFY2(ctrl->isVisible(), qPrintable(QStringLiteral("Not visible: ") + name));
            const QPointF topLeft = ctrl->mapToScene(QPointF(0.0, 0.0));
            const QPointF bottomRight = ctrl->mapToScene(QPointF(ctrl->width(), ctrl->height()));
            QVERIFY2(topLeft.x() >= 0.0 && bottomRight.x() <= window->width() + 1.0,
                     qPrintable(QStringLiteral("Overflow for %1").arg(name)));
        }
        auto *openaiHintLabel = item(window->contentItem(), QStringLiteral("openaiPriceHintLabel"));
        QVERIFY(openaiHintLabel->property("text").toString().contains(QStringLiteral("$3.00/1M audio in")));
        QCOMPARE(openaiHintLabel->property("truncated").toBool(), false);

        backend.setOpenaiBaseUrl(QStringLiteral("https://proxy.example/v1/audio/transcriptions"));
        QTest::qWait(40);
        QVERIFY(backend.openaiModelPriceHint().isEmpty());
        QCOMPARE(openaiHintLabel->isVisible(), false);
        backend.setOpenaiBaseUrl(QStringLiteral("https://api.openai.com/v1/audio/transcriptions"));
        QTest::qWait(40);
        QCOMPARE(openaiHintLabel->isVisible(), true);
        QVERIFY(backend.openaiModelPriceHint().contains(QStringLiteral("$3.00/1M audio in")));

        backend.setTranscriptionBackend(QStringLiteral("openai"));
        backend.setPostProcessBackend(QStringLiteral("gemini"));
        backend.setGeminiModel(QStringLiteral("gemini-2.5-flash"));
        QTest::qWait(40);
        auto *geminiHintLabel = item(window->contentItem(), QStringLiteral("geminiPriceHintLabel"));
        QVERIFY(geminiHintLabel);
        QCOMPARE(geminiHintLabel->isVisible(), true);
        QCOMPARE(geminiHintLabel->property("truncated").toBool(), false);
        QVERIFY(geminiHintLabel->property("text").toString().contains(QStringLiteral("$0.30/1M text in")));
        QVERIFY(!geminiHintLabel->property("text").toString().contains(QStringLiteral("/min")));

        backend.setTranscriptionBackend(QStringLiteral("gemini"));
        backend.setGeminiModel(QStringLiteral("gemini-2.5-flash"));
        QTest::qWait(40);
        for (const QString &name : {QStringLiteral("geminiModelCombo"), QStringLiteral("probeGeminiButton"),
                                    QStringLiteral("geminiPriceHintLabel")}) {
            auto *ctrl = item(window->contentItem(), name);
            QVERIFY2(ctrl, qPrintable(QStringLiteral("Missing item: ") + name));
            QVERIFY2(ctrl->isVisible(), qPrintable(QStringLiteral("Not visible: ") + name));
            const QPointF topLeft = ctrl->mapToScene(QPointF(0.0, 0.0));
            const QPointF bottomRight = ctrl->mapToScene(QPointF(ctrl->width(), ctrl->height()));
            QVERIFY2(topLeft.x() >= 0.0 && bottomRight.x() <= window->width() + 1.0,
                     qPrintable(QStringLiteral("Overflow for %1").arg(name)));
        }
        QCOMPARE(geminiHintLabel->property("truncated").toBool(), false);
        QVERIFY(geminiHintLabel->property("text").toString().contains(QStringLiteral("$1.00/1M audio in")));

        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join('\n')));
    }
};

QTEST_MAIN(VoxTests)
#include "vox_tests.moc"
