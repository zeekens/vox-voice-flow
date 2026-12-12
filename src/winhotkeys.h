#pragma once

#include <QObject>
#include <QString>

// Global Windows push-to-talk keyboard hook (WH_KEYBOARD_LL) and RegisterHotKey
// bindings for Ctrl+Alt+Space (toggle) and Win+Alt+V (open/focus).
class WinHotkeys : public QObject {
    Q_OBJECT

public:
    explicit WinHotkeys(QObject *parent = nullptr);
    ~WinHotkeys() override;

    bool install(const QString &pttKeyName = QStringLiteral("rwin"),
                 const QString &pttKey2Name = QStringLiteral("none"),
                 const QString &toggleHotkey = QStringLiteral("ctrl+alt+space"),
                 const QString &openHotkey = QStringLiteral("win+alt+v"));
    void uninstall();

    QString pttKey() const { return m_pttKey; }
    QString pttKey2() const { return m_pttKey2; }
    QString toggleHotkey() const { return m_toggleHotkey; }
    QString openHotkey() const { return m_openHotkey; }
    QString hotkeyError() const { return m_hotkeyError; }
    void setPttKey(const QString &keyName);
    void setPttKeys(const QString &primaryKey, const QString &secondaryKey);
    void setHotkeys(const QString &primaryKey, const QString &secondaryKey,
                    const QString &toggleHotkey, const QString &openHotkey);

    static unsigned int virtualKeyForName(const QString &name);
    static QString displayLabelForKey(const QString &name);
    static bool isMouseButtonKey(const QString &name);
    static bool parseHotkeyCombo(const QString &combo, unsigned int *outModifiers, unsigned int *outVk);

signals:
    void pttPressed();
    void pttReleased();
    void toggleRequested();
    void openWindowRequested();
    void hotkeyErrorChanged(const QString &error);

private:
#ifdef Q_OS_WIN
    static long long __stdcall lowLevelKeyboardProc(int nCode, unsigned long long wParam, long long lParam);
    static long long __stdcall lowLevelMouseProc(int nCode, unsigned long long wParam, long long lParam);
    static long long __stdcall hotkeyWndProc(void *hwnd, unsigned int msg, unsigned long long wParam,
                                             long long lParam);
    void updateHooks();
    void registerGlobalHotkeys();
    bool handlePttEvent(unsigned int vk, bool isDown, bool isUp);
    bool handleToggleMouseEvent(unsigned int vk, bool isDown, bool isUp);
    void createMessageWindow();
    void destroyMessageWindow();

    static WinHotkeys *s_instance;
    void *m_hook = nullptr;
    void *m_mouseHook = nullptr;
    void *m_hwnd = nullptr;
    unsigned int m_pttVk = 0;
    unsigned int m_pttVk2 = 0;
    unsigned int m_toggleMouseVk = 0;
    bool m_pttDown = false;
    bool m_pttDown2 = false;
    bool m_toggleMouseDown = false;
#endif
    QString m_pttKey = QStringLiteral("rwin");
    QString m_pttKey2 = QStringLiteral("none");
    QString m_toggleHotkey = QStringLiteral("ctrl+alt+space");
    QString m_openHotkey = QStringLiteral("win+alt+v");
    QString m_hotkeyError;
};
