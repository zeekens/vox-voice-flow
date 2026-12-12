import AppKit
import SwiftUI

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let session = Session()
    private let server = IPC()
    private let keys = Hotkeys()
    private var window: NSWindow?
    private var status: NSStatusItem!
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
        do { try server.start { [session] request in try await session.handle(request) } } catch {
            if (try? IPC.request(["command": background ? "status" : "open"])) != nil {
                NSApp.terminate(nil)
                return
            }
            session.report(error.localizedDescription, error: true)
        }
        do { try session.reload() } catch { session.report(error.localizedDescription, error: true) }
        if session.config.borderGlow { session.glow.prepare() }
        session.onOpen = { [weak self] in self?.show() }
        session.onState = { [weak self] in self?.updateStatus() }
        session.onConfig = { [weak self] in
            guard let self else { return }
            session.keyWarning = keys.install(session.config)
        }
        keys.hold = { [weak session] down in session?.hold(down) }
        keys.toggle = { [weak session] in session?.toggle() }
        keys.open = { [weak self] in self?.show() }
        keys.cancel = { [weak session] in session?.cancelHold() }
        keys.windowKey = { [weak self] in self?.handle($0) ?? false }
        session.onConfig()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let popup = NSMenu()
        popup.delegate = self
        status.menu = popup
        updateStatus()
        setupMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sleepNow), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        if !background { show() }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if AXIsProcessTrusted() != session.trusted { session.permissions() }
    }
    func applicationDidResignActive(_ notification: Notification) {
        if !session.trusted { session.cancelHold() }
    }
    @objc func sleepNow() {
        if session.active { session.cancel() }
        session.endPreview()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func windowWillClose(_ notification: Notification) {
        session.endPreview()
        if !shuttingDown { NSApp.setActivationPolicy(.accessory) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        shuttingDown = true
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
            let w = NSWindow(
                contentRect: frame, styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "Vox"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.delegate = self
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
        window?.makeKeyAndOrderFront(nil)
    }
    private func updateStatus() {
        let symbol = session.listening ? "record.circle.fill" : session.active ? "ellipsis.circle" : "waveform"
        status?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Vox · \(session.phase)")
        status?.button?.toolTip = "Vox · \(session.phase)"
    }
    @objc private func toggle() { session.toggle() }
    @objc private func cancel() { session.cancel() }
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
        add("Open Vox", #selector(show))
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
        add("Settings…", #selector(settings), ",")
        menu.addItem(
            withTitle: "Quit Vox".localized, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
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
            if !event.isARepeat { session.toggle() }
            return true
        }
        guard !(window?.firstResponder is NSTextView),
            event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return false }
        switch event.keyCode {
        case 49: if !event.isARepeat { session.toggle() }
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
