import AppKit
import ApplicationServices
import Carbon

@MainActor enum Delivery {
    static func copy(_ text: String) throws -> Int {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(text, forType: .string) else { throw VoxError("Clipboard unavailable.") }
        return board.changeCount
    }
    static func send(_ text: String, to target: NSRunningApplication?) async throws -> Bool {
        try Task.checkCancellation()
        let revision = try copy(text)
        guard let target, target.processIdentifier != getpid(), AXIsProcessTrusted() else { return false }
        // Never inject into a different app or paste a changed clipboard.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            guard target.isActive, NSPasteboard.general.changeCount == revision else { return false }
            if CGEventSource.flagsState(.combinedSessionState).intersection([
                .maskShift, .maskControl, .maskAlternate, .maskCommand,
            ]).isEmpty {
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
                else { return false }
                down.flags = .maskCommand
                up.flags = .maskCommand
                try Task.checkCancellation()
                down.postToPid(target.processIdentifier)
                up.postToPid(target.processIdentifier)
                return true
            }
        }
        return false
    }
}

@MainActor final class Hotkeys {
    private var refs = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    private var global: Any?
    private var local: Any?
    private var pressed: String?
    private var keys: Set<String> = []
    var toggle: () -> Void = {}
    var open: () -> Void = {}
    var hold: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var windowKey: (NSEvent) -> Bool = { _ in false }

    func install(_ c: Config) -> String {
        if let global {
            NSEvent.removeMonitor(global)
            self.global = nil
        }
        if let local { NSEvent.removeMonitor(local) }
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if pressed != nil {
            pressed = nil
            cancel()
        }
        keys = [c.pttKey, c.pttKey2]
        var warnings = [String]()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, user in
                    guard let user, let event else { return OSStatus(eventNotHandledErr) }
                    var token = EventHotKeyID()
                    let result = GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &token)
                    guard result == noErr, token.signature == 0x564f_5856 else { return OSStatus(eventNotHandledErr) }
                    let object = Unmanaged<Hotkeys>.fromOpaque(user).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        if token.id == 1 { object.toggle() } else { object.open() }
                    }
                    return noErr
                }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        for (index, combo) in [c.toggleHotkey, c.openHotkey].enumerated() {
            if combo == "none" { continue }
            guard let shortcut = Shortcut(combo) else {
                warnings.append("Invalid shortcut \(combo).")
                continue
            }
            let id = EventHotKeyID(signature: 0x564f_5856, id: UInt32(index + 1))
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.code, shortcut.mask, id, GetApplicationEventTarget(), 0, &ref)
            if let ref, status == noErr { refs.append(ref) } else { warnings.append("\(shortcut.display) is in use.") }
        }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            if event.type == .keyDown, self?.windowKey(event) == true { return nil }
            return event
        }
        if AXIsProcessTrusted() && keys != ["none"] {
            global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in self?.handle(event) }
        }
        if c.pttKey != "none" && c.pttKey == c.pttKey2 { warnings.append("Choose two different hold keys.") }
        return warnings.joined(separator: " ")
    }

    private func handle(_ event: NSEvent) {
        let key: String
        let down: Bool
        switch event.type {
        case .flagsChanged:
            let map: [UInt16: (String, UInt)] = [
                54: ("rcmd", 0x10), 61: ("ralt", 0x40), 62: ("rctrl", 0x2000), 60: ("rshift", 0x04),
            ]
            guard let (name, bit) = map[event.keyCode] else { return }
            key = name
            down = event.modifierFlags.rawValue & bit != 0
        case .otherMouseDown, .otherMouseUp:
            key = "mouse\(event.buttonNumber+1)"
            down = event.type == .otherMouseDown
        case .keyDown, .keyUp:
            if event.isARepeat { return }
            if event.type == .keyDown && pressed != nil && !pressed!.hasPrefix("mouse") {
                pressed = nil
                cancel()
                return
            }
            guard let f = (13...20).first(where: { Shortcut.keys["f\($0)"] == Int(event.keyCode) }) else { return }
            key = "f\(f)"
            down = event.type == .keyDown
        default: return
        }
        guard keys.contains(key) else { return }
        if down && pressed == nil {
            pressed = key
            hold(true)
        }
        if !down && pressed == key {
            pressed = nil
            hold(false)
        }
    }
}
