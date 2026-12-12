#include "winhotkeys.h"
#include "store.h"

#include <QMetaObject>
#include <QStringList>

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

bool WinHotkeys::install(const QString &pttKeyName, const QString &pttKey2Name,
                         const QString &toggleHotkey, const QString &openHotkey) {
#ifdef Q_OS_WIN
    s_instance = this;
    setHotkeys(pttKeyName, pttKey2Name, toggleHotkey, openHotkey);
    createMessageWindow();
    return m_hook != nullptr || m_mouseHook != nullptr || m_hwnd != nullptr;
#else
    Q_UNUSED(pttKeyName);
    Q_UNUSED(pttKey2Name);
    Q_UNUSED(toggleHotkey);
    Q_UNUSED(openHotkey);
    return false;
#endif
}

bool WinHotkeys::parseHotkeyCombo(const QString &combo, unsigned int *outModifiers, unsigned int *outVk) {
#ifdef Q_OS_WIN
    const QString norm = Store::normalizeHotkeyCombo(combo, QString());
    if (norm.isEmpty() || norm == QLatin1String("none"))
        return false;

    unsigned int mods = MOD_NOREPEAT;
    unsigned int vk = 0;
    for (const QString &part : norm.split(QLatin1Char('+'), Qt::SkipEmptyParts)) {
        if (part == QLatin1String("ctrl"))
            mods |= MOD_CONTROL;
        else if (part == QLatin1String("alt"))
            mods |= MOD_ALT;
        else if (part == QLatin1String("shift"))
            mods |= MOD_SHIFT;
        else if (part == QLatin1String("win"))
            mods |= MOD_WIN;
        else if (part == QLatin1String("space"))
            vk = VK_SPACE;
        else if (part.size() == 1) {
            const char c = part.at(0).toUpper().toLatin1();
            if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
                vk = static_cast<unsigned int>(c);
        } else if (part.startsWith(QLatin1Char('f'))) {
            bool ok = false;
            const int num = part.mid(1).toInt(&ok);
            if (ok && num >= 1 && num <= 24)
                vk = static_cast<unsigned int>(VK_F1 + (num - 1));
        }
    }
    if (mods == MOD_NOREPEAT || vk == 0)
        return false;
    if (outModifiers)
        *outModifiers = mods;
    if (outVk)
        *outVk = vk;
    return true;
#else
    Q_UNUSED(combo);
    Q_UNUSED(outModifiers);
    Q_UNUSED(outVk);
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
    m_toggleMouseDown = false;
    if (s_instance == this)
        s_instance = nullptr;
#endif
}

void WinHotkeys::setPttKey(const QString &keyName) {
    setPttKeys(keyName, m_pttKey2);
}

void WinHotkeys::setPttKeys(const QString &primaryKey, const QString &secondaryKey) {
    setHotkeys(primaryKey, secondaryKey, m_toggleHotkey, m_openHotkey);
}

void WinHotkeys::setHotkeys(const QString &primaryKey, const QString &secondaryKey,
                            const QString &toggleHotkey, const QString &openHotkey) {
    const QString norm1 = primaryKey.trimmed().toLower();
    const QString norm2 = secondaryKey.trimmed().toLower();
    m_pttKey = norm1.isEmpty() ? QStringLiteral("rwin") : norm1;
    m_pttKey2 = norm2.isEmpty() ? QStringLiteral("none") : norm2;
    const QString nextToggle = Store::normalizeHotkeyCombo(toggleHotkey, QStringLiteral("ctrl+alt+space"), true);
    const QString nextOpen = Store::normalizeHotkeyCombo(openHotkey, QStringLiteral("win+alt+v"));
    const bool globalChanged = (nextToggle != m_toggleHotkey || nextOpen != m_openHotkey);
    m_toggleHotkey = nextToggle;
    m_openHotkey = nextOpen;
#ifdef Q_OS_WIN
    const unsigned int prevPttVk = m_pttVk;
    const unsigned int prevPttVk2 = m_pttVk2;
    const unsigned int prevToggleMouseVk = m_toggleMouseVk;
    m_pttVk = virtualKeyForName(m_pttKey);
    m_pttVk2 = virtualKeyForName(m_pttKey2);
    m_toggleMouseVk = isMouseButtonKey(m_toggleHotkey) ? virtualKeyForName(m_toggleHotkey) : 0;
    m_pttDown = false;
    m_pttDown2 = false;
    m_toggleMouseDown = false;
    const bool pttOrMouseChanged = (prevPttVk != m_pttVk || prevPttVk2 != m_pttVk2 || prevToggleMouseVk != m_toggleMouseVk);
    if (s_instance == this) {
        updateHooks();
        if (m_hwnd && (globalChanged || pttOrMouseChanged))
            registerGlobalHotkeys();
    }
#else
    Q_UNUSED(globalChanged);
#endif
}

#ifdef Q_OS_WIN
void WinHotkeys::updateHooks() {
    const bool needKeyboardHook = (m_pttVk != 0 && !isMouseVk(m_pttVk))
                                  || (m_pttVk2 != 0 && !isMouseVk(m_pttVk2));
    const bool needMouseHook = isMouseVk(m_pttVk) || isMouseVk(m_pttVk2) || isMouseVk(m_toggleMouseVk);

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

bool WinHotkeys::handleToggleMouseEvent(unsigned int vk, bool isDown, bool isUp) {
    if (m_toggleMouseVk == 0 || vk != m_toggleMouseVk)
        return false;

    if (isDown) {
        if (!m_toggleMouseDown) {
            m_toggleMouseDown = true;
            QMetaObject::invokeMethod(this, &WinHotkeys::toggleRequested, Qt::QueuedConnection);
        }
        return true;
    }
    if (isUp) {
        m_toggleMouseDown = false;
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
    registerGlobalHotkeys();
}

void WinHotkeys::registerGlobalHotkeys() {
    if (!m_hwnd)
        return;
    HWND hwnd = static_cast<HWND>(m_hwnd);
    UnregisterHotKey(hwnd, kHotkeyToggleId);
    UnregisterHotKey(hwnd, kHotkeyOpenId);

    QStringList errors;
    auto tryReg = [&](int id, const QString &combo) {
        const QString norm = Store::normalizeHotkeyCombo(combo, QString());
        if (norm.isEmpty() || norm == QLatin1String("none"))
            return;
        unsigned int mods = 0;
        unsigned int vk = 0;
        if (!parseHotkeyCombo(norm, &mods, &vk) || !RegisterHotKey(hwnd, id, mods, vk)) {
            errors << QStringLiteral("Could not register %1 (already used by another app).")
                          .arg(Store::formatHotkeyDisplay(norm, true));
        }
    };
    if (isMouseButtonKey(m_toggleHotkey)) {
        if (m_toggleMouseVk != 0 && (m_toggleMouseVk == m_pttVk || m_toggleMouseVk == m_pttVk2)) {
            errors << QStringLiteral("%1 is already assigned to Push-to-talk; choose a different button.")
                          .arg(Store::formatHotkeyDisplay(m_toggleHotkey, true));
        }
    } else {
        tryReg(kHotkeyToggleId, m_toggleHotkey);
    }
    tryReg(kHotkeyOpenId, m_openHotkey);

    const QString nextErr = errors.join(QLatin1Char(' '));
    if (nextErr != m_hotkeyError) {
        m_hotkeyError = nextErr;
        emit hotkeyErrorChanged(m_hotkeyError);
    }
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
            if (vk != 0 && (self->handlePttEvent(vk, isDown, isUp) || self->handleToggleMouseEvent(vk, isDown, isUp)))
                return 1; // Swallow button events so browser Back/Forward or Middle-click does not trigger.
        }
    }
    return CallNextHookEx(nullptr, nCode, static_cast<WPARAM>(wParam), static_cast<LPARAM>(lParam));
}
#endif
