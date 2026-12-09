#include "winhotkeys.h"

#include <QMetaObject>

#ifdef Q_OS_WIN
#include <windows.h>

namespace {

constexpr int kHotkeyToggleId = 1;
constexpr int kHotkeyOpenId = 2;
constexpr wchar_t kHotkeyWindowClass[] = L"VoxHotkeyMessageWindow";

bool isMouseVk(unsigned int vk) {
    return vk == 0x04 || vk == 0x05 || vk == 0x06;
}

} // namespace

WinHotkeys *WinHotkeys::s_instance = nullptr;
#endif

WinHotkeys::WinHotkeys(QObject *parent) : QObject(parent) {}

WinHotkeys::~WinHotkeys() {
    uninstall();
}

bool WinHotkeys::isMouseButtonKey(const QString &name) {
    const QString key = name.trimmed().toLower();
    return key == QLatin1String("mouse3") || key == QLatin1String("mouse4") || key == QLatin1String("mouse5");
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
    if (key == QLatin1String("capslock"))
        return 0x14; // VK_CAPITAL
    if (key == QLatin1String("mouse3"))
        return 0x04; // VK_MBUTTON
    if (key == QLatin1String("mouse4"))
        return 0x05; // VK_XBUTTON1
    if (key == QLatin1String("mouse5"))
        return 0x06; // VK_XBUTTON2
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
    if (key == QLatin1String("capslock"))
        return QStringLiteral("Caps Lock");
    if (key == QLatin1String("mouse3"))
        return QStringLiteral("Mouse 3 (Middle)");
    if (key == QLatin1String("mouse4"))
        return QStringLiteral("Mouse 4 (Back)");
    if (key == QLatin1String("mouse5"))
        return QStringLiteral("Mouse 5 (Forward)");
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

bool WinHotkeys::install(const QString &pttKeyName, const QString &pttKey2Name) {
#ifdef Q_OS_WIN
    s_instance = this;
    setPttKeys(pttKeyName, pttKey2Name);
    createMessageWindow();
    return m_hook != nullptr || m_mouseHook != nullptr || m_hwnd != nullptr;
#else
    Q_UNUSED(pttKeyName);
    Q_UNUSED(pttKey2Name);
    return false;
#endif
}

void WinHotkeys::uninstall() {
#ifdef Q_OS_WIN
    if (m_hook) {
        UnhookWindowsHookEx(static_cast<HHOOK>(m_hook));
        m_hook = nullptr;
    }
    if (m_mouseHook) {
        UnhookWindowsHookEx(static_cast<HHOOK>(m_mouseHook));
        m_mouseHook = nullptr;
    }
    destroyMessageWindow();
    m_pttDown = false;
    m_pttDown2 = false;
    if (s_instance == this)
        s_instance = nullptr;
#endif
}

void WinHotkeys::setPttKey(const QString &keyName) {
    setPttKeys(keyName, m_pttKey2);
}

void WinHotkeys::setPttKeys(const QString &primaryKey, const QString &secondaryKey) {
    const QString norm1 = primaryKey.trimmed().toLower();
    const QString norm2 = secondaryKey.trimmed().toLower();
    m_pttKey = norm1.isEmpty() ? QStringLiteral("rwin") : norm1;
    m_pttKey2 = norm2.isEmpty() ? QStringLiteral("none") : norm2;
#ifdef Q_OS_WIN
    m_pttVk = virtualKeyForName(m_pttKey);
    m_pttVk2 = virtualKeyForName(m_pttKey2);
    m_pttDown = false;
    m_pttDown2 = false;
    if (s_instance == this)
        updateHooks();
#endif
}

#ifdef Q_OS_WIN
void WinHotkeys::updateHooks() {
    const bool needKeyboardHook = (m_pttVk != 0 && !isMouseVk(m_pttVk))
                                  || (m_pttVk2 != 0 && !isMouseVk(m_pttVk2));
    const bool needMouseHook = isMouseVk(m_pttVk) || isMouseVk(m_pttVk2);

    if (needKeyboardHook && !m_hook) {
        m_hook = SetWindowsHookExW(
            WH_KEYBOARD_LL,
            reinterpret_cast<HOOKPROC>(&WinHotkeys::lowLevelKeyboardProc),
            GetModuleHandleW(nullptr),
            0);
    } else if (!needKeyboardHook && m_hook) {
        UnhookWindowsHookEx(static_cast<HHOOK>(m_hook));
        m_hook = nullptr;
    }

    if (needMouseHook && !m_mouseHook) {
        m_mouseHook = SetWindowsHookExW(
            WH_MOUSE_LL,
            reinterpret_cast<HOOKPROC>(&WinHotkeys::lowLevelMouseProc),
            GetModuleHandleW(nullptr),
            0);
    } else if (!needMouseHook && m_mouseHook) {
        UnhookWindowsHookEx(static_cast<HHOOK>(m_mouseHook));
        m_mouseHook = nullptr;
    }
}

bool WinHotkeys::handlePttEvent(unsigned int vk, bool isDown, bool isUp) {
    const bool match1 = (m_pttVk != 0 && vk == m_pttVk);
    const bool match2 = (m_pttVk2 != 0 && vk == m_pttVk2);
    if (!match1 && !match2)
        return false;

    const bool wasActive = m_pttDown || m_pttDown2;
    if (isDown) {
        if (match1)
            m_pttDown = true;
        if (match2)
            m_pttDown2 = true;
        const bool nowActive = m_pttDown || m_pttDown2;
        if (!wasActive && nowActive)
            QMetaObject::invokeMethod(this, &WinHotkeys::pttPressed, Qt::QueuedConnection);
        return true;
    }
    if (isUp) {
        if (match1)
            m_pttDown = false;
        if (match2)
            m_pttDown2 = false;
        const bool nowActive = m_pttDown || m_pttDown2;
        if (wasActive && !nowActive)
            QMetaObject::invokeMethod(this, &WinHotkeys::pttReleased, Qt::QueuedConnection);
        return true;
    }
    return false;
}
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
    if (nCode == HC_ACTION && self && (self->m_pttVk != 0 || self->m_pttVk2 != 0)) {
        const auto *kb = reinterpret_cast<const KBDLLHOOKSTRUCT *>(lParam);
        // Never intercept synthetic/injected events (e.g. our own SendInput paste or AltGr helper keys).
        if (kb && (kb->flags & LLKHF_INJECTED) == 0) {
            const bool isDown = (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN);
            const bool isUp = (wParam == WM_KEYUP || wParam == WM_SYSKEYUP);
            if (self->handlePttEvent(static_cast<unsigned int>(kb->vkCode), isDown, isUp))
                return 1; // Swallow key-down/repeat/up so Start Menu, Caps Lock toggle, etc. do not fire.
        }
    }
    return CallNextHookEx(nullptr, nCode, static_cast<WPARAM>(wParam), static_cast<LPARAM>(lParam));
}

LRESULT CALLBACK WinHotkeys::lowLevelMouseProc(int nCode, unsigned long long wParam, long long lParam) {
    if (nCode == HC_ACTION
        && (wParam == WM_MBUTTONDOWN || wParam == WM_MBUTTONUP || wParam == WM_XBUTTONDOWN || wParam == WM_XBUTTONUP)) {
        WinHotkeys *self = s_instance;
        const auto *ms = reinterpret_cast<const MSLLHOOKSTRUCT *>(lParam);
        if (self && ms && (ms->flags & LLMHF_INJECTED) == 0) {
            unsigned int vk = 0;
            bool isDown = false;
            bool isUp = false;
            if (wParam == WM_MBUTTONDOWN || wParam == WM_MBUTTONUP) {
                vk = 0x04; // VK_MBUTTON
                isDown = (wParam == WM_MBUTTONDOWN);
                isUp = (wParam == WM_MBUTTONUP);
            } else {
                const WORD xbtn = HIWORD(ms->mouseData);
                if (xbtn == XBUTTON1)
                    vk = 0x05; // VK_XBUTTON1
                else if (xbtn == XBUTTON2)
                    vk = 0x06; // VK_XBUTTON2
                isDown = (wParam == WM_XBUTTONDOWN);
                isUp = (wParam == WM_XBUTTONUP);
            }
            if (vk != 0 && self->handlePttEvent(vk, isDown, isUp))
                return 1; // Swallow button events so browser Back/Forward or Middle-click does not trigger.
        }
    }
    return CallNextHookEx(nullptr, nCode, static_cast<WPARAM>(wParam), static_cast<LPARAM>(lParam));
}
#endif
