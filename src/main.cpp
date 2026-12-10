// vox — dictation desktop app and CLI powered by agy, codex, OpenAI, and Gemini.

#include <QtGlobal>
#ifdef VOX_HAS_TRAY
#include <QApplication>
#include "wintray.h"
#else
#include <QGuiApplication>
#endif
#ifdef Q_OS_WIN
#include <cstdio>
#include <windows.h>
#include "winhotkeys.h"
#endif
#include <QIcon>
#include <QKeySequence>
#include <QLocalSocket>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <QUrl>

#include "backend.h"
#include "cli.h"
#include "glow.h"
#include "store.h"
#include "theme.h"
#include "translator.h"

#ifdef Q_OS_WIN
namespace {

void attachParentConsoleIfNeeded() {
    const bool outRedirected = GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) != FILE_TYPE_UNKNOWN;
    const bool errRedirected = GetFileType(GetStdHandle(STD_ERROR_HANDLE)) != FILE_TYPE_UNKNOWN;
    const bool inRedirected = GetFileType(GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_UNKNOWN;
    if (outRedirected && errRedirected && inRedirected)
        return;
    if (!AttachConsole(ATTACH_PARENT_PROCESS))
        return;
    FILE *dummy = nullptr;
    if (!outRedirected)
        freopen_s(&dummy, "CONOUT$", "w", stdout);
    if (!errRedirected)
        freopen_s(&dummy, "CONOUT$", "w", stderr);
    if (!inRedirected)
        freopen_s(&dummy, "CONIN$", "r", stdin);
}

} // namespace
#endif

int main(int argc, char *argv[]) {
    if (argc > 1 && QString::fromLocal8Bit(argv[1]) == QLatin1String("glow"))
        return runGlowOverlay(argc, argv);

    if (isCliInvocation(argc, argv)) {
#ifdef Q_OS_WIN
        attachParentConsoleIfNeeded();
#endif
        return runCli(argc, argv);
    }

#ifdef Q_OS_WIN
    const QString shot = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT");
#else
    const QString shot = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT");
#endif
#ifdef VOX_HAS_TRAY
    QApplication app(argc, argv);
#else
    QGuiApplication app(argc, argv);
#endif
    app.setApplicationName(QStringLiteral("vox"));
    app.setApplicationVersion(QStringLiteral("0.1.0"));

    // Matches the window to vox.desktop, so the compositor (Wayland app_id)
    // and the launcher pick up the installed icon. The compiled-in copy covers
    // a run from build/, and needs qt6-svg's icon engine.
    app.setDesktopFileName(QStringLiteral("vox"));
    app.setWindowIcon(QIcon::fromTheme(QStringLiteral("vox"), QIcon(QStringLiteral(":/vox.svg"))));

    QQuickStyle::setStyle(QStringLiteral("Material"));

    // Installed before anything is translated, and every qsTr() binding is
    // re-evaluated when the Omarchy language changes.
    Translator translator;
    app.installTranslator(&translator);

    Theme theme;
    Backend backend;
    backend.setHoldEventLoop(true);

    if (shot.isEmpty() && !backend.startIpcServer()) {
        QLocalSocket sock;
        sock.connectToServer(Store().socketPath());
        if (sock.waitForConnected(200)) {
            sock.write("open\n");
            sock.flush();
            sock.waitForBytesWritten(150);
            sock.disconnectFromServer();
            return 0;
        }
    }

    bool startInTray = false;
    for (int i = 1; i < argc; ++i) {
        if (QString::fromLocal8Bit(argv[i]) == QLatin1String("--tray"))
            startInTray = true;
    }

    QQmlApplicationEngine engine;
    QObject::connect(&translator, &Translator::changed, &engine, &QQmlEngine::retranslate);
    engine.rootContext()->setContextProperty(QStringLiteral("translator"), &translator);
    engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
    engine.rootContext()->setContextProperty(QStringLiteral("backend"), &backend);
    engine.load(QUrl(QStringLiteral("qrc:/Main.qml")));
    if (engine.rootObjects().isEmpty())
        return 1;

    auto *mainWindow = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
    if (mainWindow) {
        mainWindow->setIcon(app.windowIcon());
        if (startInTray && shot.isEmpty())
            mainWindow->hide();
    }

    QObject::connect(&backend, &Backend::raiseRequested, &app, [mainWindow]() {
        if (mainWindow) {
            mainWindow->show();
            mainWindow->raise();
            mainWindow->requestActivate();
        }
    });

#ifdef Q_OS_WIN
    WinHotkeys hotkeys;
    if (shot.isEmpty()) {
        QObject::connect(&hotkeys, &WinHotkeys::hotkeyErrorChanged, &backend,
                         [&backend](const QString &err) { backend.setHotkeyWarning(err); });
        hotkeys.install(backend.pttKey(), backend.pttKey2(), backend.toggleHotkey(), backend.openHotkey());
        backend.setHotkeyWarning(hotkeys.hotkeyError());
        QObject::connect(&backend, &Backend::configChanged, &hotkeys, [&hotkeys, &backend]() {
            hotkeys.setHotkeys(backend.pttKey(), backend.pttKey2(), backend.toggleHotkey(), backend.openHotkey());
        });
        QObject::connect(&hotkeys, &WinHotkeys::pttPressed, &backend, [&backend]() {
            backend.handleHotkeyCommand(QStringLiteral("start"));
        });
        QObject::connect(&hotkeys, &WinHotkeys::pttReleased, &backend, [&backend]() {
            backend.handleHotkeyCommand(QStringLiteral("stop"));
        });
        QObject::connect(&hotkeys, &WinHotkeys::toggleRequested, &backend, &Backend::toggleRecording);
        QObject::connect(&hotkeys, &WinHotkeys::openWindowRequested, &backend, &Backend::raiseRequested);
    }
#endif

#ifdef VOX_HAS_TRAY
    WinTray *tray = nullptr;
    if (shot.isEmpty() && WinTray::isSystemTrayAvailable()) {
        app.setQuitOnLastWindowClosed(false);
        tray = new WinTray(&backend, &app);
        tray->show();
        QObject::connect(tray, &WinTray::openRequested, &backend, &Backend::raiseRequested);
        QObject::connect(tray, &WinTray::toggleDictationRequested, &backend, &Backend::toggleRecording);
        QObject::connect(tray, &WinTray::quitRequested, &app, &QCoreApplication::quit);
        QObject::connect(&backend, &Backend::notificationRequested, tray, &WinTray::showNotification);
        if (mainWindow) {
            mainWindow->setProperty("minimizeToTrayOnClose", true);
        }
    }
#endif

    if (shot.isEmpty()) {
        QTimer::singleShot(300, &app, [&backend]() { backend.prewarmGlow(); });
        QObject::connect(&app, &QCoreApplication::aboutToQuit, &app, []() { Pipeline::shutdownGlow(Store()); });
    }

    // `omarchy agent look app` runs the app offscreen with these set, to see
    // the window without a display: size it to OMARCHY_LOOK_SIZE when given,
    // press the keys in OMARCHY_LOOK_KEYS through the window's Shortcuts,
    // save it once it has settled, and quit.
    if (!shot.isEmpty()) {
        const QStringList size = qEnvironmentVariable("OMARCHY_LOOK_SIZE").split('x');
        if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
            window && size.size() == 2)
            window->resize(size[0].toInt(), size[1].toInt());
        const QStringList keys = qEnvironmentVariable("OMARCHY_LOOK_KEYS").split(' ', Qt::SkipEmptyParts);
        for (int i = 0; i < keys.size(); ++i) {
            QTimer::singleShot(800 + i * 300, &app, [&engine, key = QKeySequence(keys[i])] {
                for (QObject *shortcut : engine.rootObjects().constFirst()->findChildren<QObject *>()) {
                    if (qstrcmp(shortcut->metaObject()->className(), "QQuickShortcut") == 0
                        && shortcut->property("enabled").toBool()
                        && QKeySequence(shortcut->property("sequence").toString()) == key) {
                        QMetaObject::invokeMethod(shortcut, "activated");
                        break;
                    }
                }
            });
        }
        const int delay = qEnvironmentVariableIsSet("OMARCHY_LOOK_DELAY_MS")
                              ? qEnvironmentVariableIntValue("OMARCHY_LOOK_DELAY_MS")
                              : 1500;
        QTimer::singleShot(800 + keys.size() * 300 + delay, &app, [&engine, shot] {
            if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst()))
                window->grabWindow().save(shot);
            QCoreApplication::quit();
        });
    }

    return app.exec();
}
