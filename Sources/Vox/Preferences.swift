import AVFoundation
import FoundationModels
import ServiceManagement
import Speech
import SwiftUI

struct ValuePicker: View {
    let title: LocalizedStringKey
    let values: [String]
    @Binding var selection: String
    init(_ title: LocalizedStringKey, values: [String], selection: Binding<String>) {
        self.title = title
        self.values = values
        _selection = selection
    }
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(values, id: \.self) { value in
                Text((Config.labels[value] ?? value.uppercased()).localized).tag(value)
            }
        }
    }
}

struct Preferences: View {
    @ObservedObject var session: Session
    @State private var tab = 0
    @State private var installed: [String] = []
    @State private var installing = false
    @State private var toggle = ""
    @State private var open = ""
    var body: some View {
        VStack {
            Picker("Settings", selection: $tab) {
                Text("Speech").tag(0)
                Text("Shortcuts & delivery").tag(1)
                Text("Border glow").tag(2)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 26)
            Form {
                switch tab {
                case 0: speech
                case 1: shortcuts
                default: glow
                }
            }.formStyle(.grouped)
        }
        .onChange(of: tab) { if tab != 2 { session.endPreview() } }
        .onAppear {
            toggle = session.config.toggleHotkey
            open = session.config.openHotkey
            session.permissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            session.permissions()
        }
        .onChange(of: session.config.toggleHotkey) { _, value in toggle = value }
        .onChange(of: session.config.openHotkey) { _, value in open = value }
        .task { await refresh() }
    }
    func refresh() async {
        installed = await DictationTranscriber.installedLocales.compactMap { $0.language.languageCode?.identifier }
    }
    @ViewBuilder var speech: some View {
        let c = session.config
        Section("Dictation") {
            ValuePicker("Spoken language", values: Config.languages, selection: $session.config.language)
            ValuePicker("Speech recognition", values: Config.speech, selection: $session.config.transcriptionBackend)
            ValuePicker("Post-processor", values: Config.post, selection: $session.config.postProcessBackend)
            Text(
                (c.combined
                    ? "Speech recognition and prompt instructions run together."
                    : c.postProcessBackend == "none"
                        ? "This setup transcribes speech and applies vocabulary rules. Choose a post-processor to apply mode instructions."
                        : "Vox sends the transcript and mode instructions to the selected post-processor.").localized
            ).foregroundStyle(.secondary)
        }
        if c.postProcessBackend == "apple" && !SystemLanguageModel.default.isAvailable {
            Text("Apple Intelligence is unavailable on this Mac.").foregroundStyle(.orange)
        }
        if c.transcriptionBackend == "apple" {
            Section("On-device speech") {
                let model = session.ledger.usageEvents?.last(where: {
                    $0.backend == "apple" && $0.isAudio && (c.language == "auto" || $0.model.hasSuffix(" · " + c.language))
                })?.model ?? "Dictation · " + c.language
                modelRate("apple", model, audio: true)
                ForEach(["en", "sv"], id: \.self) { lang in
                    HStack {
                        Text(Config.labels[lang]!.localized)
                        Spacer()
                        if installed.contains(lang) {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                        } else {
                            Button("Download") {
                                installing = true
                                Task {
                                    do {
                                        try await LocalSpeech.install(lang)
                                        await refresh()
                                    } catch { session.report(error.localizedDescription, error: true) }
                                    installing = false
                                }
                            }.disabled(installing)
                        }
                    }
                }
                Text("Auto compares installed English and Swedish models and selects one transcript per recording.")
                    .foregroundStyle(.secondary)
            }
        }
        if c.transcriptionBackend == "openai" {
            APISettings(session: session, provider: "openai", model: $session.config.openaiModel)
        }
        if [c.transcriptionBackend, c.postProcessBackend].contains("gemini") {
            APISettings(session: session, provider: "gemini", model: $session.config.geminiModel)
        }
        if [c.transcriptionBackend, c.postProcessBackend].contains("agy") {
            Section("Antigravity CLI") {
                TextField("Model", text: $session.config.agyModel)
                modelRate("agy", c.agyModel, audio: c.transcriptionBackend == "agy")
                Text("Requires a signed-in agy CLI with access to the staged audio.").foregroundStyle(.secondary)
            }
        }
        if c.postProcessBackend == "codex" {
            Section("Codex CLI") {
                TextField("Model", text: $session.config.codexModel, prompt: Text("CLI default"))
                modelRate("codex", c.codexModel, audio: false)
            }
        }
        if c.transcriptionBackend == "superwhisper" {
            Section("Superwhisper CLI") {
                modelRate("superwhisper", "superwhisper", audio: true)
            }
        }
        if c.transcriptionBackend == "custom" {
            Section("Custom speech command") {
                TextField("Command", text: $session.config.customSttCommand, prompt: Text("whisper-cli -f {audio}"))
                    .font(.body.monospaced())
                modelRate("custom", "custom", audio: true)
                Text(
                    "Runs through /bin/sh. Use {audio} for the filename and print the transcript to stdout. Only enter trusted commands."
                ).foregroundStyle(.secondary)
            }
        }
        Section("Access") {
            HStack {
                Label("Microphone", systemImage: "mic")
                Spacer()
                if session.mic == .authorized {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button("Allow microphone", action: session.askMic)
                }
            }
        }
    }
    private func modelRate(_ backend: String, _ model: String, audio: Bool) -> some View {
        let events = session.ledger.usageEvents ?? []
        return ModelRateView(
            estimate: ModelHourlyEstimate.calculate(backend: backend, model: model, audio: audio,
                billing: Billing.forBackend(backend, config: session.config), events: events),
            latency: ModelLatency.estimate(backend: backend, model: model, audio: audio, events: events))
    }

    private func modePicker(_ mode: Binding<ShortcutMode?>, fallback: ShortcutMode, label: LocalizedStringKey)
        -> some View
    {
        Picker(label, selection: Binding(get: { mode.wrappedValue ?? fallback }, set: { mode.wrappedValue = $0 })) {
            Text("Hold").tag(ShortcutMode.hold)
            Text("Toggle").tag(ShortcutMode.toggle)
        }
        .labelsHidden().pickerStyle(.segmented).frame(width: 158)
    }

    private func singleKey(
        _ title: LocalizedStringKey, key: WritableKeyPath<Config, String>, mode: Binding<ShortcutMode?>
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: 12) {
                ValuePicker(
                    title, values: Config.singleKeys,
                    selection: Binding(
                        get: { session.config[keyPath: key] },
                        set: { value in
                            var c = session.config
                            c[keyPath: key] = value
                            do {
                                try c.validateShortcuts()
                                session.config = c
                            } catch { session.report(error.localizedDescription, error: true) }
                        }
                    )
                ).labelsHidden().frame(maxWidth: 170)
                modePicker(mode, fallback: .hold, label: title).disabled(session.config[keyPath: key] == "none")
            }
        }
    }

    private func applyKeys() {
        do {
            var c = session.config
            try c.set("toggle-hotkey", toggle)
            try c.set("open-hotkey", open)
            try c.validateShortcuts()
            session.config = c
            toggle = session.config.toggleHotkey
            open = session.config.openHotkey
        } catch { session.report(error.localizedDescription, error: true) }
    }

    @ViewBuilder var shortcuts: some View {
        Section("Global shortcuts") {
            singleKey("Shortcut 1", key: \.pttKey, mode: $session.config.pttKeyMode)
            singleKey("Shortcut 2", key: \.pttKey2, mode: $session.config.pttKey2Mode)
            LabeledContent("Key combination") {
                HStack(spacing: 12) {
                    TextField("Key combination", text: $toggle).labelsHidden().multilineTextAlignment(.trailing)
                        .onSubmit(applyKeys)
                    Menu("Mouse buttons", systemImage: "computermouse") {
                        ForEach(Config.mouseKeys, id: \.self) { key in
                            Button((Config.labels[key] ?? key).localized) { toggle = key }
                        }
                    }.labelStyle(.iconOnly).menuIndicator(.hidden)
                        .help("Choose a mouse button for dictation.")
                    modePicker($session.config.toggleHotkeyMode, fallback: .toggle, label: "Key combination")
                        .disabled(session.config.toggleHotkey == "none")
                }
            }
            TextField("Show Vox", text: $open).onSubmit(applyKeys)
            HStack {
                Text("Use ctrl, alt, shift or cmd with a key. Enter none to disable.").foregroundStyle(.secondary)
                Spacer()
                Button("Apply shortcuts", action: applyKeys)
                    .disabled(toggle == session.config.toggleHotkey && open == session.config.openHotkey)
            }
            if session.config.dictationShortcuts.contains(where: { $0.isModifier && $0.mode == .toggle }) {
                Text("Tap a modifier on its own to toggle recording.").foregroundStyle(.secondary)
            }
            if !session.keyWarning.isEmpty {
                HStack {
                    Text(session.keyWarning).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !session.inputMonitoring && session.config.dictationShortcuts.contains(where: \.isModifier) {
                        Button("Allow Input Monitoring", action: session.requestInputMonitoring)
                    }
                }
            }
            HStack {
                if let result = session.shortcutTest {
                    Text(result.isEmpty ? "Try a shortcut in any app.".localized : result).fontWeight(.medium)
                        .foregroundStyle(Color.iris)
                    Spacer()
                    Button("End test") { session.testShortcuts(0) }
                } else {
                    Text("Test for 20 seconds without using the microphone.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Test shortcuts") { session.testShortcuts() }.disabled(session.active)
                }
            }
        }
        Section("Delivery") {
            Toggle("Auto-paste into the active app", isOn: $session.config.autoPaste)
            Toggle("Show notifications when the border is off", isOn: $session.config.notifyOnEvents)
            if session.config.autoPaste || Config.mouseKeys.contains(session.config.toggleHotkey) {
                HStack {
                    Label(
                        session.config.autoPaste ? "Auto-paste permission" : "Mouse shortcut permission",
                        systemImage: "hand.raised"
                    )
                    Spacer()
                    if session.pasteAllowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Button(
                            session.config.autoPaste ? "Allow auto-paste" : "Allow mouse shortcut control",
                            action: session.requestPasteAccess)
                    }
                }
                if !session.pasteAllowed {
                    VStack(alignment: .leading, spacing: 6) {
                        if #available(macOS 27, *) {
                            Text("Enable Vox in Privacy & Security → Device Control and Data Access.")
                        } else {
                            Text("Enable Vox in Privacy & Security → Accessibility.")
                        }
                        Text("If Vox is already on, remove it from this list and add Vox from Applications again.")
                    }.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Section("Menu bar") {
            Toggle("Show Vox in the menu bar", isOn: $session.config.showsMenuBarIcon)
            Text("Minimize to the menu bar, then choose Open Vox from the waveform icon.")
                .foregroundStyle(.secondary)
            Toggle(
                "Start Vox at login",
                isOn: Binding(
                    get: { session.config.launchAtStartup },
                    set: { value in
                        do {
                            try CLI.login(value)
                            session.config.launchAtStartup = value
                        } catch { session.report(error.localizedDescription, error: true) }
                    }))
            if SMAppService.mainApp.status == .requiresApproval {
                Button("Open Login Items", action: SMAppService.openSystemSettingsLoginItems)
            }
        }
    }
    @ViewBuilder var glow: some View {
        Section {
            Toggle("Show border while dictating", isOn: $session.config.borderGlow)
            Toggle("Preview glow", isOn: $session.preview).onChange(of: session.preview) { session.previewGlow() }
                .disabled(!session.config.borderGlow || session.active)
            if session.preview {
                Picker("Preview", selection: $session.previewPhase) {
                    ForEach(["Listening", "Transcribing", "Completed", "Error"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).onChange(of: session.previewPhase) { session.previewGlow() }
            }
        }
        Section {
            control("Top margin", margin(\.glowTopMargin), Config.glowMarginRange, "pt")
            control("Bottom margin", margin(\.glowBottomMargin), Config.glowMarginRange, "pt")
            control("Edge inset", $session.config.glowInset, 0...40, "pt")
        } header: {
            Text("Position")
        } footer: {
            Text("Leave space for the menu bar or Dock. Edge inset applies inside these margins.")
        }
        Section("Appearance") {
            control("Intensity", $session.config.glowIntensity, 0.1...1)
            control("Corner radius", $session.config.glowCornerRadius, 0...120, "pt")
            control("Thickness", $session.config.glowBorderScale, 0.3...1.3)
            control("Orbit speed", $session.config.glowOrbitSpeed, 0.05...1.5)
            control("Fade duration", $session.config.glowFadeMs, 200...2500, "ms")
            Button("Reset defaults") {
                var c = session.config
                let defaults = Config()
                c.glowTopMargin = defaults.glowTopMargin
                c.glowBottomMargin = defaults.glowBottomMargin
                for path in [
                    \Config.glowIntensity, \.glowInset, \.glowCornerRadius, \.glowBorderScale, \.glowOrbitSpeed,
                    \.glowFadeMs,
                ] { c[keyPath: path] = defaults[keyPath: path] }
                session.config = c
            }
        }
    }
    private func margin(_ path: WritableKeyPath<Config, Double?>) -> Binding<Double> {
        Binding(get: { session.config[keyPath: path] ?? 0 }, set: { session.config[keyPath: path] = $0 })
    }

    func control(
        _ name: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String = ""
    ) -> some View {
        HStack {
            Text(name).frame(width: 125, alignment: .leading)
            Slider(value: value, in: range, step: unit.isEmpty ? 0.01 : 1)
            Text(String(format: unit.isEmpty ? "%.2f" : "%.0f %@", value.wrappedValue, unit)).monospacedDigit().frame(
                width: 76, alignment: .trailing)
        }
    }
}

struct APISettings: View {
    @ObservedObject var session: Session
    var provider: String
    @Binding var model: String
    @State private var token = ""
    @State private var saved = false
    @State private var job: Task<Void, Never>?
    @State private var pending: ModelProbe?
    @State private var progress = 0
    @State private var total = 0

    private var scope: ModelProbe.Scope { .init(provider, config: session.config) }
    private var billing: Billing { Billing.forBackend(provider, config: session.config) }
    private func estimate(_ name: String) -> ModelHourlyEstimate {
        ModelHourlyEstimate.calculate(backend: provider, model: name, audio: scope.audio, billing: billing,
            events: session.ledger.usageEvents ?? [])
    }
    private func latency(_ name: String) -> ModelLatency {
        ModelLatency.estimate(backend: provider, model: name, audio: scope.audio, events: session.ledger.usageEvents ?? [])
    }
    private var postProcessRate: String? {
        guard scope.audio, scope.text, billing.path == .meteredAPI,
            let pricing = ModelPricing.lookup(billing.provider, model), !pricing.audioOnly
        else { return nil }
        return String(format: "Text post-processing Probe rate %@.".localized, pricing.hint(audioInput: false))
    }
    private var report: ModelProbe.Report? {
        guard token.isEmpty, let result = session.modelReports[provider], result.scope == scope else { return nil }
        return result
    }
    var body: some View {
        Section(Config.labels[provider] ?? provider) {
            if Keys.environment(provider) != nil {
                Text("Using \(provider.uppercased())_API_KEY")
            } else {
                HStack {
                    SecureField(saved ? "Key saved in Keychain" : "API key", text: $token)
                    Button("Save") { save(token) }.disabled(token.trimmed.isEmpty)
                    if saved { Button("Remove", role: .destructive) { save("") } }
                }
            }
            if provider == "openai" {
                TextField("Transcription URL", text: $session.config.openaiBaseUrl)
                Text("This endpoint receives the OpenAI API key and audio.").foregroundStyle(.secondary)
            }
            HStack {
                TextField("Model", text: $model)
                if let report, !report.models.isEmpty {
                    Menu("Models") {
                        ForEach(report.models, id: \.self) { name in
                            let title = name + " · " + estimate(name).summary + " · " + latency(name).label
                            Button {
                                guard validateKey(report.credential) else { return }
                                model = name
                            } label: {
                                if name == model {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: title)
                                }
                            }
                        }
                    }.fixedSize()
                }
                if job != nil {
                    if total == 0 {
                        Text("Probing…").foregroundStyle(.secondary)
                    } else {
                        Text("\(progress) / \(total)").monospacedDigit()
                    }
                    Button("Cancel", action: cancel)
                } else if pending == nil {
                    Button("Probe", action: discover).disabled(!token.isEmpty || !saved)
                }
            }
            if !model.trimmed.isEmpty {
                ModelRateView(estimate: estimate(model), latency: latency(model), extraDetail: postProcessRate)
            }
            if let plan = pending {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        String(
                            format: "Up to %d API requests. Provider charges may apply.".localized, plan.requestLimit))
                    Group {
                        if plan.scope.audio {
                            Text("Each model must transcribe a synthetic recording of “Blue river seven”.")
                        }
                        if plan.scope.text {
                            Text("Each model must return the expected words from a text prompt.")
                        }
                        Text("Vox does not use your microphone or history for these tests.")
                    }.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Test models") { verify(plan) }
                        Button("Cancel", action: cancel)
                    }
                }
            }
            if let report {
                if report.tested == 0 {
                    Text("No compatible candidates found at this endpoint.").foregroundStyle(.secondary)
                } else {
                    Text(String(format: "Verified %d of %d models".localized, report.models.count, report.tested))
                        .foregroundStyle(.secondary)
                    if report.unavailable > 0 {
                        Text("Some checks were unavailable. Check your connection, API access and quota, then retry.")
                            .foregroundStyle(.orange)
                    }
                    if !model.trimmed.isEmpty && !report.models.contains(model.trimmed) {
                        Text("The entered model is unverified. Your setting has been kept.").foregroundStyle(.orange)
                    }
                }
            }
        }
        .onAppear(perform: refreshKey)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshKey()
        }
        .onDisappear(perform: cancel)
        .onChange(of: scope) { cancel() }
        .onChange(of: token) { cancel() }
        .onChange(of: session.keyRevision[provider]) {
            cancel()
            saved = Keys.configured(provider)
        }
    }

    // Keychain edits from another process can bypass the session's change notifications.
    private func refreshKey() {
        saved = Keys.configured(provider)
        if let expected = pending?.credential ?? session.modelReports[provider]?.credential {
            _ = validateKey(expected)
        }
    }

    private func validateKey(_ expected: ModelProbe.Credential) -> Bool {
        guard expected.matches(Keys.read(provider)) else {
            cancel()
            session.apiKeyChanged(provider)
            session.report(ModelProbe.Credential.changedMessage, error: true)
            return false
        }
        return true
    }

    private func cancel() {
        job?.cancel()
        job = nil
        pending = nil
    }

    private func discover() {
        cancel()
        total = 0
        session.modelReports[provider] = nil
        let service = WebService(config: session.config)
        job = Task { @MainActor in
            do {
                let plan = try await ModelProbe.discover(provider, using: service)
                guard !Task.isCancelled, validateKey(plan.credential) else { return }
                if plan.candidates.isEmpty {
                    session.modelReports[provider] = plan.report(models: [], unavailable: 0)
                } else {
                    pending = plan
                }
            } catch {
                guard !Task.isCancelled else { return }
                session.report(error.localizedDescription, error: true)
            }
            job = nil
        }
    }

    private func verify(_ plan: ModelProbe) {
        guard plan.scope == scope else {
            cancel()
            return
        }
        pending = nil
        progress = 0
        total = plan.candidates.count
        let service = WebService(config: session.config)
        job = Task { @MainActor in
            do {
                let result = try await plan.verify(using: service) { value in
                    if !Task.isCancelled { progress = value }
                }
                guard !Task.isCancelled, validateKey(result.credential) else { return }
                session.modelReports[provider] = result
            } catch {
                guard !Task.isCancelled else { return }
                session.report(error.localizedDescription, error: true)
            }
            job = nil
        }
    }

    func save(_ value: String) {
        do {
            try Keys.save(provider, value)
            session.apiKeyChanged(provider)
            token = ""
            saved = Keys.configured(provider)
        } catch { session.report(error.localizedDescription, error: true) }
    }
}

private struct ModelRateView: View {
    let estimate: ModelHourlyEstimate
    let latency: ModelLatency
    var extraDetail: String?
    @State private var showDetails = false

    private var tint: Color {
        switch latency.tier {
        case .fast: .green
        case .medium: .orange
        case .slow: .pink
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(estimate.summary).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            Text(latency.label)
                .font(.caption.monospacedDigit().weight(.medium))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(tint.opacity(0.19), in: Capsule())
                .fixedSize()
                .accessibilityLabel("Latency".localized + " " + latency.label)
                .help(latency.detail)
            Spacer(minLength: 0)
            Button("Details") { showDetails.toggle() }
                .buttonStyle(.borderless)
                .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(estimate.summary).font(.headline)
                        Text(estimate.details)
                        if let extraDetail { Text(extraDetail) }
                        Divider()
                        Text("\(Text(latency.label).fontWeight(.semibold)) \(latency.detail)")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16).frame(width: 336)
                    .foregroundStyle(.primary)
                }
        }
    }
}
