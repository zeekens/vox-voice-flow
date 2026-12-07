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

    bool install(const QString &pttKeyName = QStringLiteral("rwin"));
    void uninstall();

    QString pttKey() const { return m_pttKey; }
    void setPttKey(const QString &keyName);

    static unsigned int virtualKeyForName(const QString &name);
    static QString displayLabelForKey(const QString &name);

signals:
    void pttPressed();
    void pttReleased();
    void toggleRequested();
    void openWindowRequested();

private:
#ifdef Q_OS_WIN
    static long long __stdcall lowLevelKeyboardProc(int nCode, unsigned long long wParam, long long lParam);
    static long long __stdcall hotkeyWndProc(void *hwnd, unsigned int msg, unsigned long long wParam,
                                             long long lParam);
    void createMessageWindow();
    void destroyMessageWindow();

    static WinHotkeys *s_instance;
    void *m_hook = nullptr;
    void *m_hwnd = nullptr;
    unsigned int m_pttVk = 0;
    bool m_pttDown = false;
#endif
    QString m_pttKey = QStringLiteral("rwin");
};
