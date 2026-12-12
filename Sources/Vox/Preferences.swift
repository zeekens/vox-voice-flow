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
                Text("Requires a signed-in agy CLI with access to the staged audio.").foregroundStyle(.secondary)
            }
        }
        if c.postProcessBackend == "codex" {
            Section("Codex CLI") { TextField("Model", text: $session.config.codexModel, prompt: Text("CLI default")) }
        }
        if c.transcriptionBackend == "custom" {
            Section("Custom speech command") {
                TextField("Command", text: $session.config.customSttCommand, prompt: Text("whisper-cli -f {audio}"))
                    .font(.body.monospaced())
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
    @ViewBuilder var shortcuts: some View {
        Section("Delivery") {
            Toggle("Auto-paste into the active app", isOn: $session.config.autoPaste)
            Toggle("Show notifications when the border is off", isOn: $session.config.notifyOnEvents)
            Toggle(
                "Start in the menu bar at login",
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
            HStack {
                Label("Accessibility", systemImage: "accessibility")
                Spacer()
                if session.trusted {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button("Open System Settings") { session.privacy("Accessibility") }
                }
            }
            Text(
                "Enable Accessibility for global hold keys and automatic paste. Otherwise, use the toggle shortcut and paste with ⌘V."
            ).foregroundStyle(.secondary)
        }
        Section("Global shortcuts") {
            ValuePicker("Hold to talk", values: Config.holdKeys, selection: $session.config.pttKey)
            ValuePicker("Second hold key", values: Config.holdKeys, selection: $session.config.pttKey2)
            TextField("Toggle recording", text: $toggle)
            TextField("Show Vox", text: $open)
            Text("Combine ctrl, alt, shift or cmd with a key, such as ctrl+alt+space. Use none to disable.")
                .foregroundStyle(.secondary)
            if !session.keyWarning.isEmpty { Text(session.keyWarning).foregroundStyle(.orange) }
            Button("Apply shortcuts") {
                do {
                    var c = session.config
                    try c.set("toggle-hotkey", toggle)
                    try c.set("open-hotkey", open)
                    guard c.toggleHotkey != c.openHotkey || c.openHotkey == "none" else {
                        throw VoxError("Choose different shortcuts.")
                    }
                    session.config = c
                    toggle = c.toggleHotkey
                    open = c.openHotkey
                } catch { session.report(error.localizedDescription, error: true) }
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
        Section("Appearance") {
            control("Intensity", $session.config.glowIntensity, 0.1...1)
            control("Edge inset", $session.config.glowInset, 0...40, "pt")
            control("Corner radius", $session.config.glowCornerRadius, 0...120, "pt")
            control("Thickness", $session.config.glowBorderScale, 0.3...1.3)
            control("Orbit speed", $session.config.glowOrbitSpeed, 0.05...1.5)
            control("Fade duration", $session.config.glowFadeMs, 200...2500, "ms")
            Button("Reset defaults") {
                var c = session.config
                let defaults = Config()
                for path in [
                    \Config.glowIntensity, \.glowInset, \.glowCornerRadius, \.glowBorderScale, \.glowOrbitSpeed,
                    \.glowFadeMs,
                ] { c[keyPath: path] = defaults[keyPath: path] }
                session.config = c
            }
        }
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
    @State private var probing = false
    @State private var models = [String]()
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
                Text("This endpoint receives the OpenAI key and audio.").foregroundStyle(.secondary)
            }
            HStack {
                TextField("Model", text: $model)
                if !models.isEmpty {
                    Menu("Models") { ForEach(models, id: \.self) { m in Button(m) { model = m } } }.fixedSize()
                }
                Button(probing ? "Probing…" : "Probe") {
                    probing = true
                    Task {
                        do {
                            models = try await WebService(config: session.config).probe(provider)
                            session.report("Found \(models.count) models")
                        } catch { session.report(error.localizedDescription, error: true) }
                        probing = false
                    }
                }.disabled(probing || !token.isEmpty)
            }
        }.onAppear { saved = Keys.configured(provider) }
    }
    func save(_ value: String) {
        do {
            try Keys.save(provider, value)
            token = ""
            saved = Keys.configured(provider)
        } catch { session.report(error.localizedDescription, error: true) }
    }
}
