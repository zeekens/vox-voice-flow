#include "glow.h"

#include "stormitem.h"
#include "store.h"
#include "translator.h"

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
#include <QSGRendererInterface>
#include <QSurfaceFormat>
#include <QTimer>
#include <QUrl>

#include <memory>

#ifdef VOX_HAS_LAYERSHELL
#include <LayerShellQt/window.h>
#endif

GlowController::GlowController(const QString &initialPhase, const QString &modeName, const QString &message,
                               double glowIntensity, QObject *parent)
    : QObject(parent),
      m_phase(initialPhase),
      m_modeName(modeName),
      m_message(message),
      m_glowIntensity(qBound(0.10, glowIntensity, 1.00)) {}

void GlowController::setPhase(const QString &phase) {
    if (m_phase == phase)
        return;
    m_phase = phase;
    emit phaseChanged();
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

void GlowController::notifyFadeOutFinished() {
    if (m_phase == QLatin1String("hidden"))
        emit fadeOutFinished();
}

int runGlowOverlay(int argc, char *argv[]) {
    if (qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY")
        && qEnvironmentVariableIsEmpty("DISPLAY")
        && qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        return 0;

    const qint64 bootStartMs = QDateTime::currentMSecsSinceEpoch();

    QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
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
        QDir().mkpath(QFileInfo(sockPath).absolutePath());
        QLockFile sockLock(sockPath + QStringLiteral(".lock"));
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

        const QString desiredPath = sockPath + QStringLiteral(".desired");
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

    GlowController controller(initialPhase, modeName, message, glowIntensity);

    QSurfaceFormat fmt;
    fmt.setAlphaBufferSize(8);
    fmt.setRenderableType(QSurfaceFormat::OpenGL);
    QSurfaceFormat::setDefaultFormat(fmt);

    QQuickView view;
    view.setFormat(fmt);
    view.setResizeMode(QQuickView::SizeRootObjectToView);
    view.setColor(Qt::transparent);
    view.setFlags(Qt::FramelessWindowHint | Qt::WindowTransparentForInput | Qt::WindowDoesNotAcceptFocus);
    view.setPersistentSceneGraph(false);
    view.setPersistentGraphics(false);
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

    if (screenshotMode)
        view.resize(1280, 720);

    if (screenshotMode || initialPhase != QLatin1String("hidden"))
        view.show();

    QTimer idleExitTimer;
    idleExitTimer.setSingleShot(true);
    idleExitTimer.setInterval(idleTimeoutMs);
    QObject::connect(&idleExitTimer, &QTimer::timeout, &app, &QCoreApplication::quit);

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
            view.releaseResources();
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
        controller.setPhase(QStringLiteral("hidden"));
        hideFallbackTimer.start();
    };

    QTimer autoHideTimer;
    autoHideTimer.setSingleShot(true);
    QObject::connect(&autoHideTimer, &QTimer::timeout, &app, [&]() {
        beginHide();
    });

    auto applyStateUpdate = [&](const QString &cmd, const QString &mode, const QString &msg,
                                double inten, int hideAfterMs) {
        if (inten > 0.0)
            controller.setGlowIntensity(inten);
        if (!mode.isEmpty())
            controller.setModeName(mode);

        if (cmd == QLatin1String("hide")) {
            autoHideTimer.stop();
            beginHide();
            return;
        }

        if (cmd == QLatin1String("done") || cmd == QLatin1String("error")) {
            idleExitTimer.stop();
            hideFallbackTimer.stop();
            safetyTimer.start();
            controller.setMessage(msg);
            controller.setPhase(cmd);
            if (!view.isVisible())
                view.show();
            if (!screenshotMode) {
                const int dur = hideAfterMs > 0 ? hideAfterMs : (cmd == QLatin1String("error") ? 4500 : 2800);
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
                view.show();
        }
    };

    if (!screenshotMode) {
        if (initialPhase == QLatin1String("hidden")) {
            idleExitTimer.start();
        } else {
            safetyTimer.start();
            if (initialPhase == QLatin1String("done") || initialPhase == QLatin1String("error")) {
                const int dur = timeoutMs > 0 ? timeoutMs : (initialPhase == QLatin1String("error") ? 4500 : 2800);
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
        struct GlowClientState {
            QByteArray buf;
            bool handled = false;
        };
        QObject::connect(&server, &QLocalServer::newConnection, &app, [&]() {
            while (QLocalSocket *client = server.nextPendingConnection()) {
                auto state = std::make_shared<GlowClientState>();
                QObject::connect(client, &QLocalSocket::readyRead, client, [&, client, state]() {
                    if (state->handled)
                        return;
                    state->buf.append(client->readAll());
                    const qsizetype nl = state->buf.indexOf('\n');
                    if (nl < 0)
                        return;
                    state->handled = true;
                    const QByteArray raw = state->buf.left(nl).trimmed();
                    if (raw.startsWith('{')) {
                        const QJsonDocument doc = QJsonDocument::fromJson(raw);
                        if (doc.isObject()) {
                            const QJsonObject obj = doc.object();
                            applyStateUpdate(
                                obj.value(QStringLiteral("phase")).toString().trimmed(),
                                obj.value(QStringLiteral("mode")).toString().trimmed(),
                                obj.value(QStringLiteral("message")).toString().trimmed(),
                                obj.value(QStringLiteral("intensity")).toDouble(-1.0),
                                obj.value(QStringLiteral("timeoutMs")).toInt(0));
                        }
                    } else {
                        const QString line = QString::fromUtf8(raw);
                        const qsizetype sep = line.indexOf(QLatin1Char('\t'));
                        const QString cmd = sep >= 0 ? line.left(sep).trimmed() : line;
                        const QString mode = sep >= 0 ? line.mid(sep + 1).trimmed() : QString();
                        applyStateUpdate(cmd, mode, {}, -1.0, 0);
                    }
                    client->disconnectFromServer();
                });
                QObject::connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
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
        QFile::remove(sockPath);
    }
    return rc;
}
