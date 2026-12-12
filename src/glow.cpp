#include "glow.h"

#include "stormitem.h"
#include "store.h"
#include "translator.h"

#include <QCursor>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalServer>
#include <QLocalSocket>
#include <QLockFile>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickView>
#include <QQuickWindow>
#include <QScreen>
#include <QSGRendererInterface>
#include <QSurfaceFormat>
#include <QTimer>
#include <QUrl>

#include <cmath>
#include <memory>

#ifdef Q_OS_WIN
#include <windows.h>
#endif

#ifdef VOX_HAS_LAYERSHELL
#include <LayerShellQt/window.h>
#endif

GlowController::GlowController(const QString &initialPhase, const QString &modeName, const QString &message,
                               double glowIntensity, double glowInset, double glowCornerRadius,
                               double glowBorderScale, double glowOrbitSpeed, int glowFadeMs,
                               QObject *parent)
    : QObject(parent),
      m_phase(initialPhase),
      m_modeName(modeName),
      m_message(message),
      m_glowIntensity(qBound(0.10, glowIntensity, 1.00)),
      m_glowInset(qBound(0.0, glowInset, 40.0)),
      m_glowCornerRadius(qBound(0.0, glowCornerRadius, 120.0)),
      m_glowBorderScale(qBound(0.30, glowBorderScale, 1.30)),
      m_glowOrbitSpeed(qBound(0.05, glowOrbitSpeed, 1.50)),
      m_glowFadeMs(qBound(200, glowFadeMs, 2500)) {}

void GlowController::setPhase(const QString &phase) {
    if (m_phase == phase)
        return;
    m_lastLevel.invalidate();
    m_phase = phase;
    emit phaseChanged();
}

bool GlowController::reducedMotion() const {
#ifdef Q_OS_WIN
    BOOL enabled = TRUE;
    return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &enabled, 0) && !enabled;
#else
    return false;
#endif
}

void GlowController::setPreview(bool preview) {
    if (m_preview != preview)
        m_lastLevel.invalidate();
    m_preview = preview;
}

void GlowController::setVoiceLevel(double level) {
    if (m_preview || m_phase != QLatin1String("listening"))
        return;
    m_voiceLevel = qBound(0.0, level, 1.0);
    m_lastLevel.start();
}

double GlowController::voiceLevel(double age) const {
    if (m_phase != QLatin1String("listening"))
        return 0.0;
    if (m_preview)
        return qBound(0.0, 0.45 + 0.33 * std::sin(age * 4.6) + 0.18 * std::sin(age * 8.1), 1.0);
    return m_lastLevel.isValid() && m_lastLevel.elapsed() < 250 ? m_voiceLevel : 0.0;
}

void GlowController::setModeName(const QString &modeName) {
    if (m_modeName == modeName)
        return;
    m_modeName = modeName;
    emit modeNameChanged();
}

void GlowController::setMessage(const QString &message) {
    if (m_message == message)
        return;
    m_message = message;
    emit messageChanged();
}

void GlowController::setGlowIntensity(double intensity) {
    const double clamped = qBound(0.10, intensity, 1.00);
    if (qFuzzyCompare(1.0 + m_glowIntensity, 1.0 + clamped))
        return;
    m_glowIntensity = clamped;
    emit glowIntensityChanged();
}

void GlowController::setGlowMargins(int top, int bottom) {
    top = qBound(0, top, AppConfig::maxGlowMargin);
    bottom = qBound(0, bottom, AppConfig::maxGlowMargin);
    if (m_topMargin == top && m_bottomMargin == bottom)
        return;
    m_topMargin = top;
    m_bottomMargin = bottom;
    emit glowMarginsChanged();
}

void GlowController::setGlowInset(double inset) {
    const double clamped = qBound(0.0, inset, 40.0);
    if (qFuzzyCompare(1.0 + m_glowInset, 1.0 + clamped))
        return;
    m_glowInset = clamped;
    emit glowInsetChanged();
}

void GlowController::setGlowCornerRadius(double radius) {
    const double clamped = qBound(0.0, radius, 120.0);
    if (qFuzzyCompare(1.0 + m_glowCornerRadius, 1.0 + clamped))
        return;
    m_glowCornerRadius = clamped;
    emit glowCornerRadiusChanged();
}

void GlowController::setGlowBorderScale(double scale) {
    const double clamped = qBound(0.30, scale, 1.30);
    if (qFuzzyCompare(1.0 + m_glowBorderScale, 1.0 + clamped))
        return;
    m_glowBorderScale = clamped;
    emit glowBorderScaleChanged();
}

void GlowController::setGlowOrbitSpeed(double speed) {
    const double clamped = qBound(0.05, speed, 1.50);
    if (qFuzzyCompare(1.0 + m_glowOrbitSpeed, 1.0 + clamped))
        return;
    m_glowOrbitSpeed = clamped;
    emit glowOrbitSpeedChanged();
}

void GlowController::setGlowFadeMs(int fadeMs) {
    const int clamped = qBound(200, fadeMs, 2500);
    if (m_glowFadeMs == clamped)
        return;
    m_glowFadeMs = clamped;
    emit glowFadeMsChanged();
}

void GlowController::notifyFadeOutFinished() {
    if (m_phase == QLatin1String("hidden"))
        emit fadeOutFinished();
}

int runGlowOverlay(int argc, char *argv[]) {
#ifndef Q_OS_WIN
    if (qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        && qEnvironmentVariableIsEmpty("DISPLAY")
        && qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        return 0;
#endif

    const qint64 bootStartMs = QDateTime::currentMSecsSinceEpoch();

#ifndef Q_OS_WIN
    QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
#endif
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("vox-glow"));
    app.setQuitOnLastWindowClosed(false);

    Translator translator;
    app.installTranslator(&translator);

    Store store;
    const AppConfig config = store.loadConfig();

    QString initialPhase = QStringLiteral("listening");
    QString modeName = QStringLiteral("Clean Dictation");
    bool hasModeArg = false;
    QString message;
    double glowIntensity = config.glowIntensity;
    double glowInset = config.glowInset;
    int topMargin = config.glowTopMargin;
    int bottomMargin = config.glowBottomMargin;
    double glowCornerRadius = config.glowCornerRadius;
    double glowBorderScale = config.glowBorderScale;
    double glowOrbitSpeed = config.glowOrbitSpeed;
    int glowFadeMs = config.glowFadeMs;
    bool previewMode = false;
    int timeoutMs = 0;
    int idleTimeoutMs = 600000;

    const QStringList args = app.arguments();
    for (int i = 2; i < args.size(); ++i) {
        if (args[i] == QLatin1String("--phase") && i + 1 < args.size())
            initialPhase = args[++i];
        else if (args[i] == QLatin1String("--mode") && i + 1 < args.size()) {
            modeName = args[++i];
            hasModeArg = true;
        } else if (args[i] == QLatin1String("--message") && i + 1 < args.size())
            message = args[++i];
        else if (args[i] == QLatin1String("--intensity") && i + 1 < args.size())
            glowIntensity = qBound(0.10, args[++i].toDouble(), 1.00);
        else if (args[i] == QLatin1String("--inset") && i + 1 < args.size())
            glowInset = qBound(0.0, args[++i].toDouble(), 40.0);
        else if (args[i] == QLatin1String("--top-margin") && i + 1 < args.size())
            topMargin = args[++i].toInt();
        else if (args[i] == QLatin1String("--bottom-margin") && i + 1 < args.size())
            bottomMargin = args[++i].toInt();
        else if (args[i] == QLatin1String("--corner") && i + 1 < args.size())
            glowCornerRadius = qBound(0.0, args[++i].toDouble(), 120.0);
        else if (args[i] == QLatin1String("--border-scale") && i + 1 < args.size())
            glowBorderScale = qBound(0.30, args[++i].toDouble(), 1.30);
        else if (args[i] == QLatin1String("--orbit-speed") && i + 1 < args.size())
            glowOrbitSpeed = qBound(0.05, args[++i].toDouble(), 1.50);
        else if (args[i] == QLatin1String("--fade-ms") && i + 1 < args.size())
            glowFadeMs = qBound(200, args[++i].toInt(), 2500);
        else if (args[i] == QLatin1String("--preview"))
            previewMode = true;
        else if (args[i] == QLatin1String("--timeout") && i + 1 < args.size())
            timeoutMs = qMax(0, args[++i].toInt());
        else if (args[i] == QLatin1String("--idle-timeout") && i + 1 < args.size())
            idleTimeoutMs = qMax(1000, args[++i].toInt());
    }

    const QString shot = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT");
    const bool screenshotMode = !shot.isEmpty();

    const QString sockPath = store.glowSocketPath();
    QLocalServer server;

    if (!screenshotMode) {
        QDir().mkpath(store.runtimeDir());
        QLockFile sockLock(store.glowLockPath());
        sockLock.setStaleLockTime(5000);
        if (!sockLock.tryLock(500))
            return 1;

        QLocalSocket probe;
        probe.connectToServer(sockPath);
        if (probe.waitForConnected(80)) {
            QJsonObject req;
            req.insert(QStringLiteral("phase"), initialPhase);
            if (hasModeArg)
                req.insert(QStringLiteral("mode"), modeName);
            req.insert(QStringLiteral("intensity"), glowIntensity);
            req.insert(QStringLiteral("inset"), glowInset);
            req.insert(QStringLiteral("topMargin"), topMargin);
            req.insert(QStringLiteral("bottomMargin"), bottomMargin);
            req.insert(QStringLiteral("cornerRadius"), glowCornerRadius);
            req.insert(QStringLiteral("borderScale"), glowBorderScale);
            req.insert(QStringLiteral("orbitSpeed"), glowOrbitSpeed);
            req.insert(QStringLiteral("fadeMs"), glowFadeMs);
            if (previewMode)
                req.insert(QStringLiteral("preview"), true);
            if (!message.isEmpty())
                req.insert(QStringLiteral("message"), message);
            if (timeoutMs > 0)
                req.insert(QStringLiteral("timeoutMs"), timeoutMs);
            probe.write(QJsonDocument(req).toJson(QJsonDocument::Compact) + "\n");
            probe.flush();
            probe.waitForBytesWritten(80);
            probe.disconnectFromServer();
            return 0;
        }
        QLocalServer::removeServer(sockPath);
        server.setSocketOptions(QLocalServer::UserAccessOption);
        if (!server.listen(sockPath))
            return 1;

        const QString desiredPath = store.glowDesiredPath();
        QFile desiredFile(desiredPath);
        if (desiredFile.open(QIODevice::ReadOnly)) {
            const QJsonDocument dDoc = QJsonDocument::fromJson(desiredFile.readAll());
            desiredFile.close();
            if (dDoc.isObject()) {
                const QJsonObject dObj = dDoc.object();
                const qint64 tsMs = dObj.value(QStringLiteral("tsMs")).toInteger();
                if (dObj.value(QStringLiteral("phase")).toString() == QLatin1String("hide")
                    && tsMs >= bootStartMs - 500) {
                    initialPhase = QStringLiteral("hidden");
                }
            }
            QFile::remove(desiredPath);
        }
    }

    GlowController controller(initialPhase, modeName, message, glowIntensity, glowInset, glowCornerRadius,
                              glowBorderScale, glowOrbitSpeed, glowFadeMs);
    controller.setGlowMargins(topMargin, bottomMargin);
    controller.setPreview(previewMode || screenshotMode);

#ifndef Q_OS_WIN
    QSurfaceFormat fmt;
    fmt.setAlphaBufferSize(8);
    fmt.setRenderableType(QSurfaceFormat::OpenGL);
    QSurfaceFormat::setDefaultFormat(fmt);

    QQuickView view;
    view.setFormat(fmt);
#else
    QQuickView view;
#endif
    view.setResizeMode(QQuickView::SizeRootObjectToView);
    view.setColor(Qt::transparent);
#ifdef Q_OS_WIN
    view.setFlags(Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Tool
                  | Qt::WindowTransparentForInput | Qt::WindowDoesNotAcceptFocus);
#else
    view.setFlags(Qt::FramelessWindowHint | Qt::WindowTransparentForInput | Qt::WindowDoesNotAcceptFocus);
#endif
#ifdef Q_OS_WIN
    view.setPersistentSceneGraph(true);
    view.setPersistentGraphics(true);
#else
    view.setPersistentSceneGraph(false);
    view.setPersistentGraphics(false);
#endif
    QObject::connect(&translator, &Translator::changed, view.engine(), &QQmlEngine::retranslate);

#ifdef VOX_HAS_LAYERSHELL
    if (!screenshotMode) {
        if (auto *ls = LayerShellQt::Window::get(&view)) {
            ls->setLayer(LayerShellQt::Window::LayerOverlay);
            ls->setAnchors(LayerShellQt::Window::Anchors(
                LayerShellQt::Window::AnchorTop | LayerShellQt::Window::AnchorBottom
                | LayerShellQt::Window::AnchorLeft | LayerShellQt::Window::AnchorRight));
            ls->setExclusiveZone(-1);
            ls->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
            ls->setActivateOnShow(false);
            ls->setWantsToBeOnActiveScreen(true);
            ls->setScope(QStringLiteral("vox-glow"));
        }
    }
#endif

    auto *stormItem = new StormItem();
    stormItem->setPreviewBackdrop(screenshotMode);
    stormItem->setLightningStrength(static_cast<float>(glowIntensity));
    stormItem->setInset(static_cast<float>(glowInset));
    stormItem->setCornerRadius(static_cast<float>(glowCornerRadius));
    stormItem->setBorderScale(static_cast<float>(glowBorderScale));

    view.rootContext()->setContextProperty(QStringLiteral("glow"), &controller);
    view.rootContext()->setContextProperty(QStringLiteral("storm"), stormItem);
    view.setSource(QUrl(QStringLiteral("qrc:/GlowOverlay.qml")));
    if (view.status() == QQuickView::Error) {
        delete stormItem;
        return 1;
    }

    QQuickItem *rootObj = view.rootObject();
    if (!rootObj) {
        delete stormItem;
        return 1;
    }
    if (QQuickItem *host = rootObj->findChild<QQuickItem *>(QStringLiteral("stormHost"))) {
        stormItem->setParentItem(host);
        stormItem->setSize(host->size());
        QObject::connect(host, &QQuickItem::widthChanged, stormItem,
                         [host, stormItem]() { stormItem->setSize(host->size()); });
        QObject::connect(host, &QQuickItem::heightChanged, stormItem,
                         [host, stormItem]() { stormItem->setSize(host->size()); });
    } else {
        stormItem->setParentItem(rootObj);
        stormItem->setSize(rootObj->size());
        QObject::connect(rootObj, &QQuickItem::widthChanged, stormItem,
                         [rootObj, stormItem]() { stormItem->setSize(rootObj->size()); });
        QObject::connect(rootObj, &QQuickItem::heightChanged, stormItem,
                         [rootObj, stormItem]() { stormItem->setSize(rootObj->size()); });
    }

    auto showOverlayWindow = [&]() {
#ifdef Q_OS_WIN
        if (!screenshotMode) {
            QScreen *scr = QGuiApplication::screenAt(QCursor::pos());
            if (!scr)
                scr = QGuiApplication::primaryScreen();
            if (scr && view.geometry() != scr->geometry())
                view.setGeometry(scr->geometry());
        }
#endif
        if (!view.isVisible())
            view.show();
#ifdef Q_OS_WIN
        if (!screenshotMode) {
            if (HWND hwnd = reinterpret_cast<HWND>(view.winId())) {
                const LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
                const LONG_PTR wanted = WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
                if ((ex & wanted) != wanted) {
                    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | wanted);
                    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
                } else {
                    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }
#endif
    };

    if (screenshotMode)
        view.resize(1280, 720);

    if (screenshotMode || initialPhase != QLatin1String("hidden")) {
        showOverlayWindow();
    }
#ifdef Q_OS_WIN
    else if (!screenshotMode) {
        // Pre-warm the layered HWND and D3D11 swapchain at opacity 0 so first dictation needs zero cold start.
        auto warmConn = std::make_shared<QMetaObject::Connection>();
        *warmConn = QObject::connect(&view, &QQuickWindow::frameSwapped, &app, [&view, &controller, warmConn]() {
            QObject::disconnect(*warmConn);
            if (controller.phase() == QLatin1String("hidden") && view.isVisible())
                view.hide();
        });
        showOverlayWindow();
        QTimer::singleShot(1500, &app, [&view, &controller, warmConn]() {
            QObject::disconnect(*warmConn);
            if (controller.phase() == QLatin1String("hidden") && view.isVisible())
                view.hide();
        });
    }
#endif

    QTimer idleExitTimer;
    idleExitTimer.setSingleShot(true);
    idleExitTimer.setInterval(idleTimeoutMs);
    QObject::connect(&idleExitTimer, &QTimer::timeout, &app, [&]() {
        QLocalSocket guiProbe;
        guiProbe.connectToServer(store.socketPath());
        if (guiProbe.waitForConnected(40)) {
            guiProbe.disconnectFromServer();
            idleExitTimer.start();
            return;
        }
        app.quit();
    });

    QTimer safetyTimer;
    safetyTimer.setSingleShot(true);
    safetyTimer.setInterval(1800000);
    QObject::connect(&safetyTimer, &QTimer::timeout, &app, &QCoreApplication::quit);

    QTimer hideFallbackTimer;
    hideFallbackTimer.setSingleShot(true);
    hideFallbackTimer.setInterval(350);

    auto performHide = [&]() {
        hideFallbackTimer.stop();
        safetyTimer.stop();
        if (view.isVisible()) {
            view.hide();
#ifndef Q_OS_WIN
            view.releaseResources();
#endif
        }
        if (!screenshotMode)
            idleExitTimer.start();
    };

    QObject::connect(&hideFallbackTimer, &QTimer::timeout, &app, [&]() {
        if (controller.phase() == QLatin1String("hidden"))
            performHide();
    });

    auto beginHide = [&]() {
        if (!view.isVisible()) {
            controller.setPhase(QStringLiteral("hidden"));
            performHide();
            return;
        }
        hideFallbackTimer.setInterval(qMax(400, controller.glowFadeMs() + 250));
        controller.setPhase(QStringLiteral("hidden"));
        hideFallbackTimer.start();
    };

    QTimer autoHideTimer;
    autoHideTimer.setSingleShot(true);
    QObject::connect(&autoHideTimer, &QTimer::timeout, &app, [&]() {
        beginHide();
    });

    auto applyStateUpdate = [&](const QString &cmd, const QString &mode, const QString &msg,
                                double inten, double inset, double cornerR, double borderScale,
                                double orbitSpeed, int fadeMs, bool preview, int hideAfterMs) {
        if (inten > 0.0)
            controller.setGlowIntensity(inten);
        if (inset >= 0.0)
            controller.setGlowInset(inset);
        if (cornerR >= 0.0)
            controller.setGlowCornerRadius(cornerR);
        if (borderScale > 0.0)
            controller.setGlowBorderScale(borderScale);
        if (orbitSpeed > 0.0)
            controller.setGlowOrbitSpeed(orbitSpeed);
        if (fadeMs > 0)
            controller.setGlowFadeMs(fadeMs);
        if (!mode.isEmpty())
            controller.setModeName(mode);

        if (cmd == QLatin1String("shutdown")) {
            app.quit();
            return;
        }

        if (cmd == QLatin1String("hide")) {
            autoHideTimer.stop();
            beginHide();
            return;
        }

        controller.setPreview(preview);
        if (cmd == QLatin1String("done") || cmd == QLatin1String("error")) {
            idleExitTimer.stop();
            hideFallbackTimer.stop();
            safetyTimer.start();
            controller.setMessage(msg);
            controller.setPhase(cmd);
            if (!view.isVisible())
                showOverlayWindow();
            if (preview) {
                autoHideTimer.stop();
            } else if (!screenshotMode) {
                const int dur = hideAfterMs > 0 ? hideAfterMs : (cmd == QLatin1String("error") ? 4500 : 1100);
                autoHideTimer.start(dur);
            }
            return;
        }

        if (cmd == QLatin1String("listening") || cmd == QLatin1String("transcribing")) {
            idleExitTimer.stop();
            hideFallbackTimer.stop();
            safetyTimer.start();
            autoHideTimer.stop();
            controller.setMessage({});
            controller.setPhase(cmd);
            if (!view.isVisible())
                showOverlayWindow();
        }
    };

    if (!screenshotMode) {
        if (initialPhase == QLatin1String("hidden")) {
            idleExitTimer.start();
        } else {
            safetyTimer.start();
            if (!previewMode && (initialPhase == QLatin1String("done") || initialPhase == QLatin1String("error"))) {
                const int dur = timeoutMs > 0 ? timeoutMs : (initialPhase == QLatin1String("error") ? 4500 : 1100);
                autoHideTimer.start(dur);
            }
        }
    }

    QObject::connect(&controller, &GlowController::fadeOutFinished, &app, [&]() {
        if (screenshotMode) {
            app.quit();
            return;
        }
        if (controller.phase() == QLatin1String("hidden"))
            performHide();
    });

    if (!screenshotMode && server.isListening()) {
        QObject::connect(&server, &QLocalServer::newConnection, &app, [&]() {
            while (QLocalSocket *client = server.nextPendingConnection()) {
                auto readCommands = [&, client]() {
                    while (client->canReadLine()) {
                        const QByteArray raw = client->readLine().trimmed();
                        if (raw.startsWith('{')) {
                            const QJsonDocument doc = QJsonDocument::fromJson(raw);
                            if (doc.isObject()) {
                                const QJsonObject obj = doc.object();
                                // Only the meter keeps its connection open. These updates
                                // must never show the overlay or restart a hide timeout.
                                if (obj.value(QStringLiteral("level")).isDouble()) {
                                    controller.setVoiceLevel(obj.value(QStringLiteral("level")).toDouble());
                                    continue;
                                }
                                controller.setGlowMargins(
                                    obj.value(QStringLiteral("topMargin")).toInt(controller.glowTopMargin()),
                                    obj.value(QStringLiteral("bottomMargin")).toInt(controller.glowBottomMargin()));
                                applyStateUpdate(
                                    obj.value(QStringLiteral("phase")).toString().trimmed(),
                                    obj.value(QStringLiteral("mode")).toString().trimmed(),
                                    obj.value(QStringLiteral("message")).toString().trimmed(),
                                    obj.value(QStringLiteral("intensity")).toDouble(-1.0),
                                    obj.value(QStringLiteral("inset")).toDouble(-1.0),
                                    obj.value(QStringLiteral("cornerRadius")).toDouble(-1.0),
                                    obj.value(QStringLiteral("borderScale")).toDouble(-1.0),
                                    obj.value(QStringLiteral("orbitSpeed")).toDouble(-1.0),
                                    obj.value(QStringLiteral("fadeMs")).toInt(-1),
                                    obj.value(QStringLiteral("preview")).toBool(false),
                                    obj.value(QStringLiteral("timeoutMs")).toInt(0));
                            }
                        } else {
                            const QString line = QString::fromUtf8(raw);
                            const qsizetype sep = line.indexOf(QLatin1Char('\t'));
                            const QString cmd = sep >= 0 ? line.left(sep).trimmed() : line;
                            const QString mode = sep >= 0 ? line.mid(sep + 1).trimmed() : QString();
                            applyStateUpdate(cmd, mode, {}, -1.0, -1.0, -1.0, -1.0, -1.0, -1, false, 0);
                        }
                        client->disconnectFromServer();
                        return;
                    }
                };
                QObject::connect(client, &QLocalSocket::readyRead, client, readCommands);
                QObject::connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
                readCommands();
            }
        });
    }

    if (screenshotMode) {
        const int delayMs = qEnvironmentVariableIsSet("OMARCHY_LOOK_DELAY_MS")
                                ? qMax(100, qEnvironmentVariableIntValue("OMARCHY_LOOK_DELAY_MS"))
                                : 900;
        QTimer::singleShot(delayMs, &app, [&view, shot]() {
            view.grabWindow().save(shot);
            QCoreApplication::quit();
        });
    }

    const int rc = app.exec();
    if (!screenshotMode && server.isListening()) {
        server.close();
#ifndef Q_OS_WIN
        QFile::remove(sockPath);
#endif
    }
    return rc;
}
