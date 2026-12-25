import AppKit
import ApplicationServices
import Carbon

@MainActor enum Delivery {
    enum Outcome: String {
        case copied, pasteSent, needsAccess, focusChanged, clipboardChanged, manualPaste

        var message: String {
            switch self {
            case .copied: "Copied to clipboard"
            case .pasteSent: "Paste sent"
            case .needsAccess: "Auto-paste needs permission. Press ⌘V to paste."
            case .focusChanged: "Active app changed. Press ⌘V to paste."
            case .clipboardChanged: "Clipboard changed. Find the text in History."
            case .manualPaste: "Copied. Press ⌘V to paste."
            }
        }
    }

    static func copy(_ text: String) throws -> Int {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(text, forType: .string) else { throw VoxError("Clipboard unavailable.") }
        return board.changeCount
    }
    static func send(_ text: String, to target: NSRunningApplication?) async throws -> Outcome {
        try Task.checkCancellation()
        let revision = try copy(text)
        guard let target, target.processIdentifier != getpid() else { return .copied }
        // Sending ⌘V uses Core Graphics event posting. Check that specific
        // capability in the process that will send the shortcut.
        return try await paste(
            allowed: CGPreflightPostEventAccess(),
            targetActive: { target.isActive },
            clipboardUnchanged: { NSPasteboard.general.changeCount == revision },
            modifiers: { CGEventSource.flagsState(.combinedSessionState) },
            post: {
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
                else { return false }
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postToPid(target.processIdentifier)
                up.postToPid(target.processIdentifier)
                return true
            })
    }

    static func paste(
        allowed: Bool, targetActive: () -> Bool, clipboardUnchanged: () -> Bool,
        modifiers: () -> CGEventFlags, post: () -> Bool
    ) async throws -> Outcome {
        guard allowed else { return .needsAccess }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            guard clipboardUnchanged() else { return .clipboardChanged }
            guard targetActive() else { return .focusChanged }
            if modifiers().intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]).isEmpty {
                try Task.checkCancellation()
                return post() ? .pasteSent : .manualPaste
            }
        }
        return .manualPaste
    }
}

@MainActor final class Hotkeys {
    private var refs = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    private var monitors = [Any]()
    private var tap: CFMachPort?
    private var mouseTap: CFMachPort?
    private var dedicatedMouseKey: String?
    private var shortcuts = [DictationShortcut]()
    private var press = ShortcutPress()
    var action: (DictationShortcut, ShortcutPress.Action) -> Void = { _, _ in }
    var open: () -> Void = {}
    var windowKey: (NSEvent) -> Bool = { _ in false }
    var globalModifiers: Bool { tap.map(CGEvent.tapIsEnabled) ?? false }

    func reset() {
        let shortcut = press.current
        if let result = press.reset(), let shortcut { action(shortcut, result) }
    }
    func resignActive() {
        if press.current?.isModifier == true && !globalModifiers { reset() }
    }

    func uninstall() {
        reset()
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        if let mouseTap { CFMachPortInvalidate(mouseTap) }
        mouseTap = nil
        dedicatedMouseKey = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    func install(_ c: Config) -> String {
        uninstall()
        var warnings = [String]()
        var seen = Set<String>()
        shortcuts = c.dictationShortcuts.filter { item in
            guard item.key != "none" else { return false }
            guard seen.insert(item.key).inserted else {
                warnings.append("Choose different shortcuts.".localized)
                return false
            }
            return true
        }

        // Register both edges of normal shortcuts with the system. Neither
        // combinations nor standalone function keys need a keyboard monitor.
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, user in
                guard let user, let event else { return OSStatus(eventNotHandledErr) }
                var token = EventHotKeyID()
                let result = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &token)
                guard result == noErr, token.signature == 0x564f_5856 else { return OSStatus(eventNotHandledErr) }
                let object = Unmanaged<Hotkeys>.fromOpaque(user).takeUnretainedValue()
                let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let index = Int(token.id)
                MainActor.assumeIsolated {
                    if down { object.cancelModifierChord() }
                    if index == 0 {
                        if down { object.open() }
                    } else if object.shortcuts.indices.contains(index - 1) {
                        object.handle(object.shortcuts[index - 1], down: down)
                    }
                }
                return noErr
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr {
            warnings.append("Could not register global shortcuts.".localized)
        } else {
            for (index, key) in ([c.openHotkey] + shortcuts.map(\.key)).enumerated() {
                guard let combo = Shortcut(key) else { continue }
                let id = EventHotKeyID(signature: 0x564f_5856, id: UInt32(index))
                var ref: EventHotKeyRef?
                let result = RegisterEventHotKey(combo.code, combo.mask, id, GetApplicationEventTarget(), 0, &ref)
                if let ref, result == noErr {
                    refs.append(ref)
                } else {
                    warnings.append(combo.display + " " + "is already in use.".localized)
                }
            }
        }

        let useMouse = shortcuts.contains { $0.key.hasPrefix("mouse") }
        let useModifier = shortcuts.contains(where: \.isModifier)
        let listenAllowed = CGPreflightListenEventAccess()
        if useModifier && listenAllowed { installModifierTap() }
        if useModifier && !globalModifiers {
            warnings.append(
                (listenAllowed
                    ? "Could not start global modifier shortcuts. Reopen Vox."
                    : "Allow Input Monitoring to use right-side modifier keys in other apps.").localized)
        }

        // Input can still be monitored if macOS permits observation only.
        if Config.mouseKeys.contains(c.toggleHotkey), ![c.pttKey, c.pttKey2].contains(c.toggleHotkey) {
            dedicatedMouseKey = c.toggleHotkey
            if CGPreflightPostEventAccess() { installMouseTap() }
            if mouseTap == nil {
                warnings.append("Allow Vox to control other apps to suppress the mouse button’s usual action.".localized)
            }
        }
        let mouse: NSEvent.EventTypeMask = [.otherMouseDown, .otherMouseUp]
        if useMouse {
            if let global = NSEvent.addGlobalMonitorForEvents(
                matching: mouse,
                handler: { [weak self] event in
                    self?.mouseButton(event)
                })
            {
                monitors.append(global)
            } else {
                warnings.append("Could not monitor mouse shortcuts in other apps.".localized)
            }
        }
        var localMask: NSEvent.EventTypeMask = [.keyDown]
        if useMouse { localMask.formUnion(mouse) }
        if useModifier && !globalModifiers {
            localMask.formUnion([.flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown])
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: localMask,
            handler: { [weak self] event in
                guard let self else { return event }
                switch event.type {
                case .flagsChanged: self.modifier(event.keyCode, flags: UInt64(event.modifierFlags.rawValue))
                case .leftMouseDown, .rightMouseDown: self.press.mouseDown()
                case .otherMouseDown, .otherMouseUp:
                    self.mouseButton(event)
                    if self.dedicatedMouseKey == "mouse\(event.buttonNumber + 1)" { return nil }
                case .keyDown:
                    if !self.globalModifiers { self.cancelModifierChord() }
                    if self.windowKey(event) { return nil }
                default: break
                }
                return event
            })
        {
            monitors.append(local)
        }
        return warnings.joined(separator: " ")
    }

    private func installMouseTap() {
        let mask: CGEventMask = (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
        let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let object = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
                let handled = MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        object.reset()
                        if let tap = object.mouseTap { CGEvent.tapEnable(tap: tap, enable: true) }
                        return false
                    }
                    guard type == .otherMouseDown || type == .otherMouseUp,
                        let key = object.dedicatedMouseKey,
                        key == "mouse\(event.getIntegerValueField(.mouseEventButtonNumber) + 1)",
                        let shortcut = object.shortcuts.first(where: { $0.key == key })
                    else { return false }
                    let down = type == .otherMouseDown
                    if down { object.press.mouseDown() }
                    object.handle(shortcut, down: down)
                    return true
                }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        mouseTap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func installModifierTap() {
        // Only flags identify the modifier. Other events disarm a pending
        // tap without inspecting typed characters or mouse locations.
        let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let object = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    switch type {
                    case .tapDisabledByTimeout, .tapDisabledByUserInput:
                        object.reset()
                        if let tap = object.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    case .keyDown: object.cancelModifierChord()
                    case .leftMouseDown, .rightMouseDown, .otherMouseDown: object.press.mouseDown()
                    case .flagsChanged:
                        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                        object.modifier(code, flags: event.flags.rawValue)
                    default: break
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func cancelModifierChord() {
        if press.current?.isModifier == true { reset() }
    }
    private func modifier(_ code: UInt16, flags: UInt64) {
        let mapped = DictationShortcut.modifiers[code]
        if press.current?.key != mapped?.key { cancelModifierChord() }
        guard let mapped, let shortcut = shortcuts.first(where: { $0.key == mapped.key }) else { return }
        let down = flags & mapped.bit != 0
        if down {
            let otherFlags = UInt64(NSEvent.ModifierFlags([.shift, .control, .option, .command]).rawValue)
            if (flags & otherFlags).nonzeroBitCount > 1 { return }
        }
        handle(shortcut, down: down)
    }
    private func mouseButton(_ event: NSEvent) {
        if event.type == .otherMouseDown { press.mouseDown() }
        let key = "mouse\(event.buttonNumber + 1)"
        guard let shortcut = shortcuts.first(where: { $0.key == key }) else { return }
        handle(shortcut, down: event.type == .otherMouseDown)
    }
    private func handle(_ shortcut: DictationShortcut, down: Bool) {
        if let result = press.handle(shortcut, down: down) { action(shortcut, result) }
    }
}
