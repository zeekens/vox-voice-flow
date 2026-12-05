#include "glow.h"

#include "stormitem.h"
#include "store.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQmlContext>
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

GlowController::GlowController(const QString &initialPhase, const QString &modeName, bool previewBackdrop,
                               QObject *parent)
    : QObject(parent),
      m_phase(initialPhase),
      m_modeName(modeName),
      m_previewBackdrop(previewBackdrop) {}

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

void GlowController::notifyFadeOutFinished() {
    if (m_phase == QLatin1String("hidden"))
        emit fadeOutFinished();
}

int runGlowOverlay(int argc, char *argv[]) {
    QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("vox-glow"));

    QString initialPhase = QStringLiteral("listening");
    QString modeName = QStringLiteral("Clean Dictation");
    const QStringList args = app.arguments();
    for (int i = 2; i < args.size(); ++i) {
        if (args[i] == QLatin1String("--phase") && i + 1 < args.size())
            initialPhase = args[++i];
        else if (args[i] == QLatin1String("--mode") && i + 1 < args.size())
            modeName = args[++i];
    }

    const QString shot = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT");
    const bool screenshotMode = !shot.isEmpty();

    Store store;
    const QString sockPath = store.glowSocketPath();
    QLocalServer server;

    if (!screenshotMode) {
        QLocalSocket probe;
        probe.connectToServer(sockPath);
        if (probe.waitForConnected(80)) {
            const QByteArray payload = (initialPhase + QLatin1Char('\t') + modeName).toUtf8() + "\n";
            probe.write(payload);
            probe.flush();
            probe.waitForBytesWritten(80);
            probe.disconnectFromServer();
            return 0;
        }
        QDir().mkpath(QFileInfo(sockPath).absolutePath());
        QLocalServer::removeServer(sockPath);
        server.listen(sockPath);
    }

    GlowController controller(initialPhase, modeName, screenshotMode);

    QSurfaceFormat fmt;
    fmt.setAlphaBufferSize(8);
    fmt.setRenderableType(QSurfaceFormat::OpenGL);
    QSurfaceFormat::setDefaultFormat(fmt);

    QQuickView view;
    view.setFormat(fmt);
    view.setResizeMode(QQuickView::SizeRootObjectToView);
    view.setColor(Qt::transparent);
    view.setFlags(Qt::FramelessWindowHint | Qt::WindowTransparentForInput | Qt::WindowDoesNotAcceptFocus);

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

    view.rootContext()->setContextProperty(QStringLiteral("glow"), &controller);
    view.rootContext()->setContextProperty(QStringLiteral("storm"), stormItem);
    view.setSource(QUrl(QStringLiteral("qrc:/GlowOverlay.qml")));
    if (view.status() == QQuickView::Error) {
        delete stormItem;
        return 1;
    }

    if (QQuickItem *rootObj = view.rootObject()) {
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
        }
    }

    if (screenshotMode)
        view.resize(1280, 720);

    view.show();

    QTimer safetyTimer;
    safetyTimer.setSingleShot(true);
    safetyTimer.setInterval(300000);
    QObject::connect(&safetyTimer, &QTimer::timeout, &app, &QCoreApplication::quit);
    if (!screenshotMode)
        safetyTimer.start();

    QObject::connect(&controller, &GlowController::fadeOutFinished, &app, &QCoreApplication::quit);

    if (!screenshotMode && server.isListening()) {
        QObject::connect(&server, &QLocalServer::newConnection, &app, [&]() {
            while (QLocalSocket *client = server.nextPendingConnection()) {
                auto buf = std::make_shared<QByteArray>();
                QObject::connect(client, &QLocalSocket::readyRead, &app, [&, client, buf]() {
                    buf->append(client->readAll());
                    const qsizetype nl = buf->indexOf('\n');
                    if (nl < 0)
                        return;
                    const QString line = QString::fromUtf8(buf->left(nl)).trimmed();
                    const qsizetype sep = line.indexOf(QLatin1Char('\t'));
                    const QString cmd = sep >= 0 ? line.left(sep).trimmed() : line;
                    const QString mode = sep >= 0 ? line.mid(sep + 1).trimmed() : QString();
                    safetyTimer.start();
                    if (!mode.isEmpty())
                        controller.setModeName(mode);
                    if (cmd == QLatin1String("hide"))
                        controller.setPhase(QStringLiteral("hidden"));
                    else if (cmd == QLatin1String("listening") || cmd == QLatin1String("transcribing"))
                        controller.setPhase(cmd);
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
