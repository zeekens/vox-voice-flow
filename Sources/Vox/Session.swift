import AVFoundation
import AppKit
import Network
import SwiftUI
import UserNotifications

enum Page: String, CaseIterable, Identifiable {
    case history = "History"
    case modes = "Modes"
    case vocabulary = "Vocabulary"
    case settings = "Settings"
    case usage = "Usage"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .history: "clock.arrow.circlepath"
        case .modes: "square.stack.3d.up"
        case .vocabulary: "character.book.closed"
        case .settings: "gearshape"
        case .usage: "chart.bar"
        }
    }
}

@MainActor final class Session: ObservableObject {
    @Published var page = Page.history { didSet { if page != .settings { endPreview() } } }
    @Published var phase = "Idle" { didSet { onState() } }
    @Published var message = ""
    @Published var isError = false
    private var showingSaveError = false
    let voice = VoiceMeter()
    var config: Config {
        get { settings }
        set { saveConfig(newValue) }
    }

    // Editors only discard their draft after a successful disk commit.
    @discardableResult func saveConfig(_ newValue: Config) -> Bool {
        guard newValue != settings else { return true }
        do {
            // Allow temporarily empty fields while editing. Validate again at the
            // service boundary for legacy preferences and worker requests.
            for path in [\Config.openaiModel, \.geminiModel, \.agyModel, \.codexModel]
            where settings[keyPath: path] != newValue[keyPath: path] {
                _ = try ModelID.checked(newValue[keyPath: path], allowEmpty: true)
            }
            settings = try store.saveChanges(from: settings, to: newValue)
            if showingSaveError { report("") }
            return true
        } catch {
            report(error.localizedDescription, error: true)
            showingSaveError = true
            return false
        }
    }

    @Published private var settings = Config() {
        didSet {
            guard oldValue != config else { return }
            for provider in ["openai", "gemini"]
            where ModelProbe.Scope(provider, config: oldValue)
                != ModelProbe.Scope(provider, config: config)
            {
                modelReports[provider] = nil
            }
            if oldValue.dictationShortcuts != config.dictationShortcuts || oldValue.openHotkey != config.openHotkey {
                onConfig()
            }
            if oldValue.showsMenuBarIcon != config.showsMenuBarIcon || oldValue.menuBarColor != config.menuBarColor {
                onMenuBarChanged()
            }
            if !config.borderGlow {
                endPreview()
                glow.hide(config, now: true)
            } else if preview {
                previewGlow()
            }
        }
    }
    private var ledgerRevision = 0
    @Published var ledger = Ledger() {
        didSet {
            ledgerRevision += 1
            usageReports.removeAll()
            modelStats = ModelStats()
            refreshHistory()
        }
    }
    private var modelStats = ModelStats()

    func modelSummary(_ backend: String, _ model: String, audio: Bool, billing: Billing) -> ModelStats.Summary {
        modelStats.summary(backend, model, audio: audio, billing: billing, ledger: ledger)
    }

    private var usageReports = [UsagePeriod: (start: Date?, report: UsageReport)]()

    // Rebuild usage rows only after a ledger change or a new time boundary.
    func usageReport(_ period: UsagePeriod, now: Date = Date(), calendar: Calendar = .current) -> UsageReport {
        // Events are stamped from whole-second ISO dates.
        let start = period.cutoff(now: now, calendar: calendar).map {
            Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.up))
        }
        if let cached = usageReports[period], cached.start == start { return cached.report }
        let result = period.report(ledger, now: now, calendar: calendar)
        usageReports[period] = (start, result)
        return result
    }
    @Published var historyQuery = "" { didSet { refreshHistory() } }
    private(set) var visibleHistory = [Entry]()
    @Published var selected: String? {
        didSet { if oldValue != selected { raw = entry?.ok == false } }
    }
    @Published var raw = false
    @Published var testDialog = false
    @Published var shortcuts = false
    @Published var modelReports = [String: ModelProbe.Report]()
    @Published var keyRevision = [String: Int]()
    @Published var keyWarning = ""
    @Published var pasteAllowed = CGPreflightPostEventAccess()
    private(set) var lastDelivery: Delivery.Outcome?
    @Published var inputMonitoring = CGPreflightListenEventAccess()
    @Published var globalModifiers = false
    @Published private(set) var shortcutTest: String?
    private var testTimer: Task<Void, Never>?
    @Published var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var preview = false
    @Published var previewPhase = "Listening"
    let store: Store
    let micDevice: Microphone
    var deliverText: (String, NSRunningApplication?) async throws -> Delivery.Outcome = Delivery.send
    private var warmup: LocalSpeech.Warmup?
    private var preconnections = [NWConnection]()
    init(store: Store = .main, microphone: Microphone = Microphone()) {
        self.store = store
        self.micDevice = microphone
    }
    let glow = Glow()
    var onState: () -> Void = {}
    var onOpen: () -> Void = {}
    var onConfig: () -> Void = {}
    var onMenuBarChanged: () -> Void = {}
    var resetShortcutPress: () -> Void = {}
    var active: Bool { phase != "Idle" }
    var listening: Bool { phase == "Listening" }
    var entry: Entry? { visibleHistory.first { $0.id == selected } }
    private var recording: RecordingDevice?
    private var target: NSRunningApplication?
    private var folder: URL?
    private var job: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var generation = 0
    private var isHold = false
    private var options: [String: String] = [:]
    private var snapshot = Config()
    private var notice: Task<Void, Never>?

    func reload() throws {
        settings = try store.config()
        ledger = try store.ledger()
    }

    func apiKeyChanged(_ provider: String) {
        modelReports[provider] = nil
        keyRevision[provider, default: 0] += 1
    }
    private func refreshHistory() {
        visibleHistory =
            historyQuery.isEmpty
            ? ledger.history
            : ledger.history.filter {
                $0.rawText.localizedCaseInsensitiveContains(historyQuery)
                    || $0.finalText.localizedCaseInsensitiveContains(historyQuery)
            }
        if entry == nil { selected = visibleHistory.first?.id }
    }
    func moveSelection(by offset: Int) {
        guard let index = visibleHistory.firstIndex(where: { $0.id == selected }) else { return }
        selected = visibleHistory[min(visibleHistory.count - 1, max(0, index + offset))].id
    }
    func updateLedger(_ edit: (inout Ledger) -> Void) {
        do {
            ledger = try store.record(edit)
        } catch { report(error.localizedDescription, error: true) }
    }
    func report(_ value: String, error: Bool = false) {
        notice?.cancel()
        showingSaveError = false
        message = error ? Diagnostic.redact(value) : value
        isError = error
        if !error && !value.isEmpty {
            notice = Task {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                message = ""
            }
        }
    }
    func copy(_ text: String) {
        do {
            _ = try Delivery.copy(text)
            report("Copied to clipboard")
        } catch { report(error.localizedDescription, error: true) }
    }
    func permissions() {
        let access = CGPreflightPostEventAccess()
        let input = CGPreflightListenEventAccess()
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        let refreshKeys =
            input != inputMonitoring
            || (access != pasteAllowed && Config.mouseKeys.contains(config.toggleHotkey))
        if access != pasteAllowed { pasteAllowed = access }
        if microphone != mic { mic = microphone }
        if input != inputMonitoring { inputMonitoring = input }
        if refreshKeys { onConfig() }
    }
    func requestInputMonitoring() {
        if !CGRequestListenEventAccess() { privacy("ListenEvent") }
        permissions()
    }
    func requestPasteAccess() {
        if !CGRequestPostEventAccess() { privacy("Accessibility") }
        permissions()
    }
    func askMic() {
        if mic == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                permissions()
            }
        } else {
            privacy("Microphone")
        }
    }
    func privacy(_ kind: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(kind)") {
            NSWorkspace.shared.open(url)
        }
    }
    func endPreview() {
        if preview {
            preview = false
            glow.hide(config, now: true)
        }
    }
    func previewGlow() {
        guard !active else { return }
        if preview {
            glow.show(previewPhase, detail: config.mode.name, config: config, preview: true)
        } else {
            glow.hide(config)
        }
    }
    private func signal(_ title: String, _ detail: String = "", needsAttention: Bool = false) {
        if snapshot.borderGlow {
            glow.show(
                title, detail: detail.isEmpty ? snapshot.mode.name : detail, config: snapshot,
                timeout: needsAttention || title == "Error" ? 4500 : title == "Completed" ? 1100 : 0)
        } else if snapshot.notifyOnEvents && Bundle.main.bundleIdentifier != nil {
            let body = detail.isEmpty ? snapshot.mode.name : detail
            Task {
                let center = UNUserNotificationCenter.current()
                guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
                let item = UNMutableNotificationContent()
                item.title = "Vox · \(title)"
                item.body = body
                try? await center.add(.init(identifier: "vox.phase", content: item, trigger: nil))
            }
        }
    }

    func toggle() {
        do {
            if active { try stopOrCancel() } else { try start() }
        } catch { report(error.localizedDescription, error: true) }
    }

    private func stopOrCancel(overrides: [String: String] = [:]) throws {
        if listening { try stop(overrides: overrides) } else { cancel() }
    }
    func testShortcuts(_ milliseconds: Int = 20000) {
        testTimer?.cancel()
        if shortcutTest != nil { resetShortcutPress() }
        guard !active, milliseconds > 0 else {
            shortcutTest = nil
            return
        }
        shortcutTest = ""
        testTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(min(milliseconds, 60000))) } catch { return }
            self?.testShortcuts(0)
        }
    }
    func windowShortcut(_ key: String) {
        shortcut(.init(key: key, mode: .toggle), .toggle)
    }
    func shortcut(_ binding: DictationShortcut, _ action: ShortcutPress.Action) {
        if shortcutTest != nil {
            let label: String
            switch action {
            case .startHold: label = "Hold"
            case .endHold: label = "Released"
            case .toggle: label = "Toggle"
            case .cancelHold: label = "Cancelled"
            }
            shortcutTest = binding.display + " · " + label.localized
            return
        }
        switch action {
        case .startHold: hold(true)
        case .endHold: hold(false)
        case .toggle: toggle()
        case .cancelHold: cancelHold()
        }
    }
    func hold(_ down: Bool) {
        if down {
            guard !active else { return }
            do { try start(held: true) } catch { report(error.localizedDescription, error: true) }
        } else if isHold {
            isHold = false
            if phase == "Starting" { cancel() } else if listening { try? stop() }
        }
    }
    func cancelHold() { if isHold { cancel() } }
    func start(held: Bool = false, overrides: [String: String] = [:]) throws {
        guard !active else { throw VoxError("Vox is already active.") }
        if shortcutTest != nil { testShortcuts(0) }
        snapshot = try CLI.overrides(overrides, config: config)
        options = overrides
        target = NSWorkspace.shared.frontmostApplication
        lastDelivery = nil
        isHold = held
        generation += 1
        let token = generation
        endPreview()
        phase = "Starting"
        report("")
        job = Task {
            if held { try? await Task.sleep(for: .milliseconds(110)) }
            guard generation == token else { return }
            let granted = await micDevice.authorize()
            mic = AVCaptureDevice.authorizationStatus(for: .audio)
            guard generation == token else { return }
            do {
                guard granted else {
                    throw VoxError("Allow Vox microphone access in System Settings → Privacy & Security → Microphone.")
                }
                let dir = try store.scratch()
                folder = dir
                let recorder = try micDevice.make(dir.appending(path: "speech.wav"))
                guard recorder.record() else { throw VoxError("Cannot start the microphone. Check the audio input.") }
                recording = recorder
                voice.elapsed = 0
                phase = "Listening"
                signal(phase)
                preconnections = WebService.preconnect(snapshot)
                if snapshot.transcriptionBackend == "apple" { warmup = LocalSpeech.warm(snapshot) }
                if snapshot.transcriptionBackend == "agy" || snapshot.postProcessBackend == "agy" {
                    let model = snapshot.agyModel
                    Task { try? await AgyWorker.shared.prepare(model) }
                }
                meter = Task {
                    while generation == token && listening {
                        guard recorder.isRecording else {
                            fail(VoxError("Microphone disconnected."))
                            return
                        }
                        recorder.updateMeters()
                        voice.sample(power: recorder.averagePower(forChannel: 0), time: recorder.currentTime)
                        if snapshot.borderGlow { glow.setLevel(voice.level) }
                        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    }
                }
            } catch { fail(error) }
        }
    }
    func stop(overrides: [String: String] = [:]) throws {
        if phase == "Starting" {
            cancel()
            return
        }
        guard listening, let recorder = recording else { throw VoxError("No recording is active.") }
        let updated = options.merging(overrides) { $1 }
        let next = try CLI.overrides(updated, config: snapshot)
        if snapshot != next {
            warmup?.cancel()
            warmup = nil
        }
        snapshot = next
        options = updated
        isHold = false
        meter?.cancel()
        voice.level = 0
        phase = "Transcribing"
        let token = generation
        job = Task {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard token == generation else { return }
            recorder.stop()
            recording = nil
            let paste = options["paste"].map { $0 == "yes" } ?? snapshot.autoPaste
            await execute(.audio(recorder.url), token: token, deliver: options["paste"] != "no", paste: paste)
        }
    }
    func submit(_ input: Input, config: Config) {
        guard !active else { return }
        endPreview()
        generation += 1
        let token = generation
        snapshot = config
        target = nil
        report("")
        phase = "Processing"
        job = Task { await execute(input, token: token, deliver: false, paste: false) }
    }

    private func execute(_ input: Input, token: Int, deliver: Bool, paste: Bool) async {
        do {
            var pipeline = Pipeline(store: store)
            pipeline.warmup = warmup
            let entry = try await pipeline.run(input, config: snapshot) { [weak self] stage in
                Task { @MainActor in
                    guard let self, self.generation == token, self.active else { return }
                    self.phase = stage
                    self.signal(stage)
                }
            }
            try Task.checkCancellation()
            guard token == generation else { return }
            let revision = ledgerRevision
            let saved = try await store.append(entry)
            // A deletion, reset or CLI reload may have landed while the write
            // was in flight. Never restore an older snapshot over that edit.
            ledger = revision == ledgerRevision ? saved : try store.ledger()
            try Task.checkCancellation()
            guard token == generation else { return }
            if visibleHistory.first?.id == entry.id { selected = entry.id }
            if !deliver { page = .history }
            guard entry.ok else { throw VoxError(entry.error) }
            var outcome: Delivery.Outcome?
            if deliver {
                outcome = try await deliverText(entry.finalText, paste ? target : nil)
            }
            guard token == generation else { return }
            if let outcome {
                lastDelivery = outcome
                if outcome == .needsAccess { pasteAllowed = false }
            }
            let detail = outcome?.message ?? "Saved to History"
            finish()
            signal("Completed", detail, needsAttention: deliver && paste && outcome != .pasteSent && outcome != .copied)
            report(detail)
        } catch {
            if token == generation { fail(error) }
        }
    }
    func cancel() {
        endPreview()
        generation += 1
        job?.cancel()
        finish()
        glow.hide(config, now: true)
        report("Cancelled")
    }
    private func finish() {
        for connection in preconnections { connection.cancel() }
        preconnections.removeAll()
        warmup?.cancel()
        warmup = nil
        meter?.cancel()
        meter = nil
        recording?.stop()
        recording = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        isHold = false
        target = nil
        phase = "Idle"
        voice.level = 0
        job = nil
    }
    private func fail(_ error: Error) {
        finish()
        report(error.localizedDescription, error: true)
        signal("Error", message)
    }
    private func startFromCLI(_ options: [String: String]) async throws {
        try start(overrides: options)
        let token = generation
        await job?.value
        if generation != token { throw VoxError("Recording cancelled.") }
        if isError { throw VoxError(message) }
    }
    func handle(_ request: JSON) async throws -> JSON {
        let options = request["options"] as? [String: String] ?? [:]
        switch request.string("command") {
        case "open": onOpen()
        case "status":
            return [
                "ok": true, "pid": getpid(), "recording": listening, "busy": active, "phase": phase,
                "warmWorkerRunning": await AgyWorker.shared.running,
                "accessibility": AXIsProcessTrusted(), "pasteAllowed": CGPreflightPostEventAccess(),
                "lastDelivery": lastDelivery?.rawValue ?? "",
                "inputMonitoring": inputMonitoring, "globalModifiers": globalModifiers,
                "microphoneAllowed": mic == .authorized, "shortcutWarning": keyWarning,
                "testingShortcuts": shortcutTest != nil, "shortcutTestResult": shortcutTest ?? "",
            ]
        case "test-shortcuts":
            guard !active else { throw VoxError("A dictation is active.") }
            testShortcuts(Int(options["timeout"] ?? "") ?? 20000)
        case "start": try await startFromCLI(options)
        case "stop": try stop(overrides: options)
        case "toggle":
            if active { try stopOrCancel(overrides: options) } else { try await startFromCLI(options) }
        case "cancel": cancel()
        case "reload":
            let setting = request.string("setting")
            if setting.isEmpty {
                try reload()
            } else {
                settings = try store.config()
            }
            if setting == "openai-key" || setting == "gemini-key" { apiKeyChanged(String(setting.dropLast(4))) }
        case "worker": try await AgyWorker.shared.prepare(config.agyModel)
        case "agy":
            guard let data = Data(base64Encoded: request.string("config")) else {
                throw VoxError("Invalid worker request.")
            }
            let settings = try JSONDecoder().decode(Config.self, from: data)
            let dir = try store.scratch()
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = request.string("file")
            let output = try await AgyWorker.shared.generate(
                config: settings, text: file.isEmpty ? request.string("text") : nil,
                audio: file.isEmpty ? nil : URL(filePath: file), duration: request["duration"] as? Double ?? 0,
                scratch: dir)
            return ["ok": true, "output": try JSONEncoder().encode(output).base64EncodedString()]
        case "glow":
            guard !active else { throw VoxError("A dictation is active.") }
            var c = config
            for (arg, key) in [
                "intensity": "intensity", "inset": "inset", "corner": "corner", "border-scale": "thickness",
                "orbit-speed": "orbit", "fade-ms": "fade",
            ] {
                if let value = options[arg] { try c.set("glow-" + key, value) }
            }
            let name = options["phase"] ?? "listening"
            if name == "hide" {
                glow.hide(c)
            } else {
                let title = name == "done" ? "Completed" : name.capitalized
                glow.show(
                    title, detail: options["message"] ?? options["mode"] ?? c.mode.name, config: c,
                    timeout: options["preview"] != nil ? 0 : Int(options["timeout"] ?? "") ?? 4000, preview: true)
            }
        default: throw VoxError("Unknown Vox command.")
        }
        return ["ok": true, "phase": phase, "recording": listening]
    }
}
