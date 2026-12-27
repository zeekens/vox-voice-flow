import CoreGraphics
import Foundation

// Keep the event tap independent of SwiftUI, disk I/O and the recorder.
// The callback only filters events and forwards small values to the main queue.
final class ShortcutTap {
    enum Event {
        case disabled, keyDown, click
        case flags(UInt16, UInt64)
        case dedicatedMouse(Bool)
    }

    private let button: Int64?
    private let deliver: @MainActor (Event) -> Void
    private var port: CFMachPort!
    private var mousePressed = false  // owned by the tap thread
    var enabled: Bool { CGEvent.tapIsEnabled(tap: port) }

    init?(button: Int64? = nil, deliver: @escaping @MainActor (Event) -> Void) {
        self.button = button
        self.deliver = deliver
        let events: [CGEventType] =
            button == nil
            ? [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            : [.otherMouseDown, .otherMouseUp]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: button == nil ? .listenOnly : .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let tap = Unmanaged<ShortcutTap>.fromOpaque(context).takeUnretainedValue()
                    return tap.filter(type, event) ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else { return nil }
        port = tap
        // Retain the callback context until invalidation removes the source.
        let thread = Thread { [self] in
            let mode = CFRunLoopMode.defaultMode!
            withExtendedLifetime(self) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, mode)
                while CFMachPortIsValid(tap) {
                    CFRunLoopRunInMode(mode, 60, false)
                }
            }
        }
        thread.name = "Vox shortcuts"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { CFMachPortInvalidate(port) }

    private func enqueue(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            guard let self, CFMachPortIsValid(port) else { return }
            deliver(event)
        }
    }

    private func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            mousePressed = false
            enqueue(.disabled)
            if CFMachPortIsValid(port) { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        if let button {
            guard type == .otherMouseDown || type == .otherMouseUp,
                event.getIntegerValueField(.mouseEventButtonNumber) == button
            else { return false }
            let down = type == .otherMouseDown
            guard down || mousePressed else { return false }
            mousePressed = down
            enqueue(.dedicatedMouse(down))
            return true
        }
        switch type {
        case .keyDown:
            // No pending modifier chord is possible for ordinary typing.
            if !event.flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]).isEmpty {
                enqueue(.keyDown)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: enqueue(.click)
        case .flagsChanged:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            enqueue(.flags(code, event.flags.rawValue))
        default: break
        }
        return false
    }
}
