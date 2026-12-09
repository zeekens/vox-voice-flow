#pragma once

#include <QObject>
#include <QPointer>
#include <QString>

class Backend;
class QAction;
class QActionGroup;
class QMenu;
class QSystemTrayIcon;

// Persistent Windows system tray icon, quick-mode/language menu, notifications,
// and HKCU Run startup toggle.
class WinTray : public QObject {
    Q_OBJECT

public:
    explicit WinTray(Backend *backend, QObject *parent = nullptr);
    ~WinTray() override;

    void show();
    void showNotification(const QString &title, const QString &body, int timeoutMs = 3000);

    static bool isSystemTrayAvailable();
    static bool setLaunchAtStartup(bool enabled, const QString &exePath);

signals:
    void openRequested();
    void toggleDictationRequested();
    void quitRequested();

private:
    void rebuildDynamicMenus();
    void refreshState();

    Backend *m_backend = nullptr;
    QSystemTrayIcon *m_tray = nullptr;
    QMenu *m_menu = nullptr;
    QAction *m_openAction = nullptr;
    QAction *m_toggleAction = nullptr;
    QMenu *m_modeMenu = nullptr;
    QActionGroup *m_modeGroup = nullptr;
    QMenu *m_langMenu = nullptr;
    QActionGroup *m_langGroup = nullptr;
    QAction *m_quitAction = nullptr;
};
