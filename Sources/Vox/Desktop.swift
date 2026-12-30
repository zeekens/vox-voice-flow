import AppKit
import SwiftUI

private final class VoxWindow: NSWindow {
    var minimizeToMenuBar: (() -> Bool)?

    override func miniaturize(_ sender: Any?) {
        if minimizeToMenuBar?() != true { super.miniaturize(sender) }
    }
}

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let session = Session()
    private let server = IPC()
    private let keys = Hotkeys()
    private var window: VoxWindow?
    private var status: NSStatusItem?
    private var background = false
    private var shuttingDown = false

    static func run(background: Bool) {
        let app = NSApplication.shared
        let desktop = Desktop()
        desktop.background = background
        app.delegate = desktop
        app.setActivationPolicy(background ? .accessory : .regular)
        withExtendedLifetime(desktop) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if let folder = ProcessInfo.processInfo.environment["VOX_SNAPSHOTS"] {
                Task {
                    do { try await captureViews(in: URL(filePath: folder)) } catch {
                        print(error)
                        NSApp.terminate(nil)
                    }
                }
                return
            }
        #endif
        if NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            == keyAELaunchedAsLogInItem
        {
            background = true
            NSApp.setActivationPolicy(.accessory)
        }
        do {
            try server.start { [session] request in try await session.handle(request) }
        } catch is IPC.AlreadyRunning {
            // A simultaneous launch can acquire the lock just before listen().
            // Never install a second set of shortcuts or a second menu bar item.
            let command = background ? "status" : "open"
            Task {
                for _ in 0..<20 {
                    if (try? IPC.request(["command": command], timeout: 1)) != nil { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                NSApp.terminate(nil)
            }
            return
        } catch {
            session.report(error.localizedDescription, error: true)
        }
        do { try session.reload() } catch { session.report(error.localizedDescription, error: true) }
        if session.config.borderGlow { session.glow.prepare() }
        session.onOpen = { [weak self] in self?.show() }
        session.onState = { [weak self] in self?.updateStatus() }
        session.onMenuBarChanged = { [weak self] in self?.updateMenuBar() }
        session.onConfig = { [weak self] in
            guard let self else { return }
            session.keyWarning = keys.install(session.config)
            session.globalModifiers = keys.globalModifiers
        }
        keys.action = { [weak session] key, action in session?.shortcut(key, action) }
        session.resetShortcutPress = { [weak keys] in keys?.reset() }
        keys.open = { [weak self] in self?.show() }
        keys.windowKey = { [weak self] in self?.handle($0) ?? false }
        session.onConfig()
        updateMenuBar()
        setupMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sleepNow), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshPermissions), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshPermissions), name: NSWorkspace.didWakeNotification, object: nil)
        if !background { show() }
    }
    @objc private func refreshPermissions() { session.permissions() }
    func applicationDidBecomeActive(_ notification: Notification) { refreshPermissions() }
    func applicationDidResignActive(_ notification: Notification) {
        keys.resignActive()
    }
    @objc func sleepNow() {
        keys.reset()
        if session.active { session.cancel() }
        session.endPreview()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func windowWillClose(_ notification: Notification) {
        session.endPreview()
        if !shuttingDown && status?.isVisible == true { NSApp.setActivationPolicy(.accessory) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        shuttingDown = true
        keys.uninstall()
        session.cancel()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await AgyWorker.shared.close()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 0.5)
    }

    @objc func show() {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 1030, height: 690)
            let w = VoxWindow(
                contentRect: frame, styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "Vox"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.minimizeToMenuBar = { [weak self] in self?.minimizeToMenuBar() ?? false }
            let content = NSHostingView(rootView: RootView(session: session))
            content.sizingOptions = []
            w.contentView = content
            w.contentMinSize = NSSize(width: 840, height: 550)
            w.setContentSize(frame.size)
            w.center()
            #if !DEBUG
                w.setFrameAutosaveName("VoxMain")
            #endif
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
    private func minimizeToMenuBar() -> Bool {
        guard let window, status?.isVisible == true else { return false }
        session.endPreview()
        window.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        return true
    }
    private func updateMenuBar() {
        if session.config.showsMenuBarIcon {
            if status != nil { return updateStatus() }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let popup = NSMenu()
            popup.delegate = self
            item.menu = popup
            status = item
            updateStatus()
            if (background || window != nil) && window?.isVisible != true && window?.isMiniaturized != true {
                NSApp.setActivationPolicy(.accessory)
            }
        } else {
            NSApp.setActivationPolicy(.regular)
            if let status { NSStatusBar.system.removeStatusItem(status) }
            status = nil
        }
    }
    private func updateStatus() {
        guard let button = status?.button else { return }
        let symbol = session.listening ? "record.circle.fill" : session.active ? "ellipsis.circle" : "waveform"
        let label = "Vox · \(session.phase)"
        button.image = MenuBarColor.icon(symbol, label: label, color: session.config.menuBarColor)
        button.toolTip = label
    }
    @objc private func toggle() { session.toggle() }
    @objc private func cancel() { session.cancel() }
    @objc private func openFromMenuBar() {
        // Change activation policy after the status menu finishes tracking.
        perform(#selector(show), with: nil, afterDelay: 0, inModes: [.default])
    }
    @objc private func settingsFromMenuBar() {
        perform(#selector(settings), with: nil, afterDelay: 0, inModes: [.default])
    }
    @objc private func settings() {
        show()
        session.page = .settings
    }
    @objc private func help() {
        show()
        session.shortcuts = true
    }
    @objc private func choose(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { session.config.activeModeId = id }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ name: String, _ action: Selector, _ key: String = "") {
            menu.addItem(withTitle: name.localized, action: action, keyEquivalent: key).target = self
        }
        add("Open Vox", #selector(openFromMenuBar))
        add(
            session.listening ? "Stop dictation" : session.active ? "Cancel processing" : "Start dictation",
            #selector(toggle))
        if session.listening { add("Cancel", #selector(cancel)) }
        let modes = NSMenu()
        for mode in session.config.modes {
            let item = modes.addItem(withTitle: mode.displayName, action: #selector(choose), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.id
            item.state = session.config.activeModeId == mode.id ? .on : .off
        }
        menu.addItem(withTitle: "Mode".localized, action: nil, keyEquivalent: "").submenu = modes
        menu.addItem(.separator())
        if !session.inputMonitoring && session.config.dictationShortcuts.contains(where: \.isModifier) {
            add("Allow Input Monitoring", #selector(allowInput))
        }
        if session.config.autoPaste && !session.pasteAllowed {
            add("Allow auto-paste", #selector(allowPaste))
        }
        add("Settings…", #selector(settingsFromMenuBar), ",")
        menu.addItem(
            withTitle: "Quit Vox".localized, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    @objc private func allowInput() { session.requestInputMonitoring() }
    @objc private func allowPaste() { session.requestPasteAccess() }
    private func setupMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let main = submenu("Vox")
        main.addItem(
            withTitle: "About Vox", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""
        )
        main.addItem(withTitle: "Settings…".localized, action: #selector(settings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: "Hide Vox", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(
            withTitle: "Quit Vox".localized, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("Edit")
        for (name, key, action) in [
            ("Undo", "z", "undo:"), ("Redo", "Z", "redo:"), ("Cut", "x", "cut:"), ("Copy", "c", "copy:"),
            ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let view = submenu("Window")
        view.addItem(withTitle: "Open Vox", action: #selector(show), keyEquivalent: "0").target = self
        view.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        view.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = view
        submenu("Help").addItem(withTitle: "Keyboard Shortcuts", action: #selector(help), keyEquivalent: "?").target =
            self
        NSApp.mainMenu = bar
    }
    private func handle(_ event: NSEvent) -> Bool {
        guard event.window == window, window?.isKeyWindow == true, window?.attachedSheet == nil else { return false }
        if event.keyCode == 53 && session.active {
            session.cancel()
            return true
        }
        if event.modifierFlags.contains(.control) && event.keyCode == 15 {
            if !event.isARepeat { session.windowShortcut("ctrl+r") }
            return true
        }
        guard !(window?.firstResponder is NSTextView),
            event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return false }
        switch event.keyCode {
        case 49: if !event.isARepeat { session.windowShortcut("space") }
        case 122: session.shortcuts = true
        case 125, 126:
            guard session.page == .history, !session.visibleHistory.isEmpty else { return false }
            session.moveSelection(by: event.keyCode == 125 ? 1 : -1)
        case 8:
            guard session.page == .history, let entry = session.entry else { return false }
            session.copy(session.raw || !entry.ok ? entry.rawText : entry.finalText)
        default:
            if let n = Int(event.characters ?? ""), (1...5).contains(n) {
                session.page = Page.allCases[n - 1]
            } else if event.characters == "?" {
                session.shortcuts = true
            } else {
                return false
            }
        }
        return true
    }
}

#if DEBUG
    extension Desktop {
        // Render only this app's view, without screen recording or a global key monitor.
        private func captureViews(in folder: URL) async throws {
            try Store.prepare(folder)
            try session.reload()
            show()
            for page in Page.allCases {
                session.page = page
                try await Task.sleep(for: .milliseconds(480))
                guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(
                    to: folder.appending(path: page.rawValue + ".png"))
            }
            NSApp.terminate(nil)
        }
    }
#endif
