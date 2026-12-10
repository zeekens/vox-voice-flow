#include "wintray.h"

#include "backend.h"

#include <QAction>
#include <QActionGroup>
#include <QCursor>
#include <QDir>
#include <QFile>
#include <QIcon>
#include <QMenu>
#include <QStandardPaths>
#include <QSystemTrayIcon>
#include <QVariantMap>

#ifdef Q_OS_WIN
#include <windows.h>
#endif

WinTray::WinTray(Backend *backend, QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_tray(new QSystemTrayIcon(QIcon(QStringLiteral(":/vox.svg")), this)),
      m_menu(new QMenu()) {
    m_openAction = m_menu->addAction(tr("Open Vox"), this, &WinTray::openRequested);
    m_toggleAction = m_menu->addAction(tr("Start or stop dictation"), this, &WinTray::toggleDictationRequested);
    m_menu->addSeparator();
    m_modeMenu = m_menu->addMenu(tr("Mode"));
    m_langMenu = m_menu->addMenu(tr("Language"));
    m_menu->addSeparator();
    m_quitAction = m_menu->addAction(tr("Quit"), this, &WinTray::quitRequested);

#ifndef Q_OS_WIN
    m_tray->setContextMenu(m_menu);
#endif
    m_tray->setToolTip(QStringLiteral("Vox"));

    connect(m_tray, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) {
            emit openRequested();
        } else if (reason == QSystemTrayIcon::Context && m_menu) {
            m_menu->popup(QCursor::pos());
            m_menu->activateWindow();
#ifdef Q_OS_WIN
            if (HWND hwnd = reinterpret_cast<HWND>(m_menu->winId()))
                SetForegroundWindow(hwnd);
#endif
        }
    });

    if (m_backend) {
        connect(m_backend, &Backend::statusChanged, this, &WinTray::refreshState);
        connect(m_backend, &Backend::configChanged, this, [this]() {
            rebuildDynamicMenus();
            refreshState();
        });
    }

    rebuildDynamicMenus();
    refreshState();
}

WinTray::~WinTray() {
    if (m_tray)
        m_tray->hide();
    delete m_menu;
}

void WinTray::show() {
    if (m_tray)
        m_tray->show();
}

void WinTray::showNotification(const QString &title, const QString &body, int timeoutMs) {
    if (!m_tray || !m_tray->isVisible())
        return;
    m_tray->showMessage(title, body, QSystemTrayIcon::Information, timeoutMs > 0 ? timeoutMs : 3000);
}

bool WinTray::isSystemTrayAvailable() {
    return QSystemTrayIcon::isSystemTrayAvailable();
}

bool WinTray::setLaunchAtStartup(bool enabled, const QString &exePath) {
#ifdef Q_OS_WIN
    HKEY key = nullptr;
    const LSTATUS openRc = RegCreateKeyExW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Run",
        0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
    if (openRc != ERROR_SUCCESS || !key)
        return false;

    LSTATUS rc = ERROR_SUCCESS;
    if (enabled) {
        const QString nativeExe = QDir::toNativeSeparators(exePath);
        const std::wstring cmd = QStringLiteral("\"%1\" --tray").arg(nativeExe).toStdWString();
        rc = RegSetValueExW(key, L"Vox", 0, REG_SZ,
                            reinterpret_cast<const BYTE *>(cmd.c_str()),
                            static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t)));
    } else {
        rc = RegDeleteValueW(key, L"Vox");
        if (rc == ERROR_FILE_NOT_FOUND)
            rc = ERROR_SUCCESS;
    }
    RegCloseKey(key);
    return rc == ERROR_SUCCESS;
#else
    QString autostartDir = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    if (autostartDir.isEmpty())
        autostartDir = QDir::homePath() + QStringLiteral("/.config");
    autostartDir += QStringLiteral("/autostart");
    const QString desktopPath = autostartDir + QStringLiteral("/vox.desktop");

    if (enabled) {
        if (!QDir().mkpath(autostartDir))
            return false;
        QFile file(desktopPath);
        if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate))
            return false;
        const QByteArray contents = QStringLiteral(
                                        "[Desktop Entry]\n"
                                        "Type=Application\n"
                                        "Name=Vox\n"
                                        "Comment=Voice dictation app\n"
                                        "Exec=\"%1\" --tray\n"
                                        "Icon=vox\n"
                                        "Terminal=false\n"
                                        "X-GNOME-Autostart-enabled=true\n")
                                        .arg(exePath)
                                        .toUtf8();
        const bool ok = (file.write(contents) == contents.size());
        file.close();
        return ok;
    }

    if (QFile::exists(desktopPath))
        return QFile::remove(desktopPath);
    return true;
#endif
}

void WinTray::rebuildDynamicMenus() {
    if (!m_backend || !m_modeMenu || !m_langMenu)
        return;

    m_modeMenu->clear();
    delete m_modeGroup;
    m_modeGroup = new QActionGroup(m_modeMenu);
    m_modeGroup->setExclusive(true);
    const QVariantList modes = m_backend->modes();
    const QString activeId = m_backend->activeModeId();
    for (const QVariant &v : modes) {
        const QVariantMap map = v.toMap();
        const QString id = map.value(QStringLiteral("id")).toString();
        const QString name = map.value(QStringLiteral("name")).toString();
        QAction *act = m_modeMenu->addAction(name);
        act->setCheckable(true);
        act->setChecked(id == activeId);
        m_modeGroup->addAction(act);
        connect(act, &QAction::triggered, this, [this, id]() {
            if (m_backend)
                m_backend->selectMode(id);
        });
    }

    m_langMenu->clear();
    delete m_langGroup;
    m_langGroup = new QActionGroup(m_langMenu);
    m_langGroup->setExclusive(true);
    const QString activeLang = m_backend->language();
    const QList<QPair<QString, QString>> langs = {
        {QStringLiteral("auto"), tr("Auto (EN / SV)")},
        {QStringLiteral("en"), tr("English")},
        {QStringLiteral("sv"), tr("Swedish")},
    };
    for (const auto &pair : langs) {
        QAction *act = m_langMenu->addAction(pair.second);
        act->setCheckable(true);
        act->setChecked(activeLang == pair.first);
        m_langGroup->addAction(act);
        connect(act, &QAction::triggered, this, [this, code = pair.first]() {
            if (m_backend)
                m_backend->setLanguage(code);
        });
    }
}

void WinTray::refreshState() {
    if (!m_backend || !m_tray || !m_toggleAction)
        return;

    if (m_backend->recording()) {
        m_toggleAction->setText(tr("Stop recording"));
        m_tray->setToolTip(QStringLiteral("Vox — %1 (%2)").arg(tr("Listening"), m_backend->activeModeName()));
    } else if (m_backend->busy()) {
        m_toggleAction->setText(tr("Working..."));
        m_tray->setToolTip(QStringLiteral("Vox — %1").arg(tr("Transcribing...")));
    } else {
        m_toggleAction->setText(tr("Start or stop dictation"));
        m_tray->setToolTip(QStringLiteral("Vox — %1").arg(m_backend->activeModeName()));
    }
}
