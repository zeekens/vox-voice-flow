#include "winhotkeys.h"

#include <QMetaObject>

#ifdef Q_OS_WIN
#include <windows.h>

namespace {

constexpr int kHotkeyToggleId = 1;
constexpr int kHotkeyOpenId = 2;
constexpr wchar_t kHotkeyWindowClass[] = L"VoxHotkeyMessageWindow";

} // namespace

WinHotkeys *WinHotkeys::s_instance = nullptr;
#endif

WinHotkeys::WinHotkeys(QObject *parent) : QObject(parent) {}

WinHotkeys::~WinHotkeys() {
    uninstall();
}

unsigned int WinHotkeys::virtualKeyForName(const QString &name) {
    const QString key = name.trimmed().toLower();
    if (key.isEmpty() || key == QLatin1String("rwin"))
        return 0x5C; // VK_RWIN
    if (key == QLatin1String("apps"))
        return 0x5D; // VK_APPS
    if (key == QLatin1String("rctrl"))
        return 0xA3; // VK_RCONTROL
    if (key == QLatin1String("ralt"))
        return 0xA5; // VK_RMENU
    if (key == QLatin1String("none"))
        return 0;
    if (key.startsWith(QLatin1Char('f'))) {
        bool ok = false;
        const int num = key.mid(1).toInt(&ok);
        if (ok && num >= 13 && num <= 24)
            return static_cast<unsigned int>(0x7C + (num - 13)); // VK_F13..VK_F24
    }
    return 0x5C;
}

QString WinHotkeys::displayLabelForKey(const QString &name) {
    const QString key = name.trimmed().toLower();
    if (key.isEmpty() || key == QLatin1String("rwin"))
        return QStringLiteral("Right Win");
    if (key == QLatin1String("apps"))
        return QStringLiteral("Menu / Apps");
    if (key == QLatin1String("rctrl"))
        return QStringLiteral("Right Ctrl");
    if (key == QLatin1String("ralt"))
        return QStringLiteral("Right Alt");
    if (key == QLatin1String("none"))
        return QStringLiteral("Disabled");
    if (key.startsWith(QLatin1Char('f'))) {
        bool ok = false;
        const int num = key.mid(1).toInt(&ok);
        if (ok && num >= 13 && num <= 24)
            return QStringLiteral("F%1").arg(num);
    }
    return QStringLiteral("Right Win");
}

bool WinHotkeys::install(const QString &pttKeyName) {
#ifdef Q_OS_WIN
    s_instance = this;
    setPttKey(pttKeyName);

    if (!m_hook) {
        m_hook = SetWindowsHookExW(
            WH_KEYBOARD_LL,
            reinterpret_cast<HOOKPROC>(&WinHotkeys::lowLevelKeyboardProc),
            GetModuleHandleW(nullptr),
            0);
    }
    createMessageWindow();
    return m_hook != nullptr || m_hwnd != nullptr;
#else
    Q_UNUSED(pttKeyName);
    return false;
#endif
}

void WinHotkeys::uninstall() {
#ifdef Q_OS_WIN
    if (m_hook) {
        UnhookWindowsHookEx(static_cast<HHOOK>(m_hook));
        m_hook = nullptr;
    }
    destroyMessageWindow();
    m_pttDown = false;
    if (s_instance == this)
        s_instance = nullptr;
#endif
}

void WinHotkeys::setPttKey(const QString &keyName) {
    const QString normalized = keyName.trimmed().toLower();
    m_pttKey = normalized.isEmpty() ? QStringLiteral("rwin") : normalized;
#ifdef Q_OS_WIN
    m_pttVk = virtualKeyForName(m_pttKey);
    m_pttDown = false;
#endif
}

#ifdef Q_OS_WIN
void WinHotkeys::createMessageWindow() {
    if (m_hwnd)
        return;

    HINSTANCE hInst = GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = reinterpret_cast<WNDPROC>(&WinHotkeys::hotkeyWndProc);
    wc.hInstance = hInst;
    wc.lpszClassName = kHotkeyWindowClass;
    RegisterClassExW(&wc);

    HWND hwnd = CreateWindowExW(0, kHotkeyWindowClass, L"VoxHotkeys", 0, 0, 0, 0, 0,
                                HWND_MESSAGE, nullptr, hInst, nullptr);
    if (!hwnd)
        return;

    m_hwnd = hwnd;
    RegisterHotKey(hwnd, kHotkeyToggleId, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_SPACE);
    RegisterHotKey(hwnd, kHotkeyOpenId, MOD_WIN | MOD_ALT | MOD_NOREPEAT, 'V');
}

void WinHotkeys::destroyMessageWindow() {
    if (!m_hwnd)
        return;
    HWND hwnd = static_cast<HWND>(m_hwnd);
    m_hwnd = nullptr;
    UnregisterHotKey(hwnd, kHotkeyToggleId);
    UnregisterHotKey(hwnd, kHotkeyOpenId);
    DestroyWindow(hwnd);
}

LRESULT CALLBACK WinHotkeys::hotkeyWndProc(void *rawHwnd, unsigned int msg, unsigned long long wParam,
                                           long long lParam) {
    HWND hwnd = static_cast<HWND>(rawHwnd);
    if (msg == WM_HOTKEY && s_instance) {
        if (wParam == kHotkeyToggleId) {
            QMetaObject::invokeMethod(s_instance, &WinHotkeys::toggleRequested, Qt::QueuedConnection);
            return 0;
        }
        if (wParam == kHotkeyOpenId) {
            QMetaObject::invokeMethod(s_instance, &WinHotkeys::openWindowRequested, Qt::QueuedConnection);
            return 0;
        }
    }
    return DefWindowProcW(hwnd, static_cast<UINT>(msg), static_cast<WPARAM>(wParam), static_cast<LPARAM>(lParam));
}

LRESULT CALLBACK WinHotkeys::lowLevelKeyboardProc(int nCode, unsigned long long wParam, long long lParam) {
    WinHotkeys *self = s_instance;
    if (nCode == HC_ACTION && self && self->m_pttVk != 0) {
        const auto *kb = reinterpret_cast<const KBDLLHOOKSTRUCT *>(lParam);
        // Never intercept synthetic/injected events (e.g. our own SendInput paste or AltGr helper keys).
        if (kb && (kb->flags & LLKHF_INJECTED) == 0 && kb->vkCode == self->m_pttVk) {
            const bool isDown = (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN);
            const bool isUp = (wParam == WM_KEYUP || wParam == WM_SYSKEYUP);
            if (isDown) {
                if (!self->m_pttDown) {
                    self->m_pttDown = true;
                    QMetaObject::invokeMethod(self, &WinHotkeys::pttPressed, Qt::QueuedConnection);
                }
                return 1; // Swallow key-down and key-repeat so Start Menu / Win+Click never fires.
            }
            if (isUp) {
                if (self->m_pttDown) {
                    self->m_pttDown = false;
                    QMetaObject::invokeMethod(self, &WinHotkeys::pttReleased, Qt::QueuedConnection);
                }
                return 1;
            }
        }
    }
    return CallNextHookEx(nullptr, nCode, static_cast<WPARAM>(wParam), static_cast<LPARAM>(lParam));
}
#endif
