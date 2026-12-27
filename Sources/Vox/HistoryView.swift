import SwiftUI

struct HistoryView: View {
    @ObservedObject var session: Session
    @State private var rerun: Entry?
    @State private var confirm = false
    var body: some View {
        if session.ledger.history.isEmpty {
            welcome
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 8) {
                    TextField("Search history", text: $session.historyQuery).textFieldStyle(.roundedBorder)
                        .padding(.horizontal, 10)
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(session.visibleHistory) { entry in
                                    Button {
                                        session.selected = entry.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(entry.modeName.localized).font(.caption.weight(.medium)).lineLimit(
                                                    1)
                                                Spacer()
                                                if let date = try? Date(entry.timestamp, strategy: .iso8601) {
                                                    Text(date, style: .relative).font(.caption).lineLimit(1)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Text(entry.ok ? entry.finalText : entry.rawText).lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }.padding(11).background(
                                            session.selected == entry.id ? Color.iris.opacity(0.13) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 10)
                                        ).contentShape(Rectangle())
                                    }.buttonStyle(.plain).id(entry.id)
                                }
                            }.padding(.horizontal, 9)
                        }.onChange(of: session.selected) { _, id in
                            if let id { reader.scrollTo(id) }
                        }
                    }
                    Button("Clear history…", role: .destructive) { confirm = true }.buttonStyle(.borderless)
                        .confirmationDialog("Delete every transcript?", isPresented: $confirm) {
                            Button("Clear history", role: .destructive) {
                                session.updateLedger { $0.history.removeAll() }
                            }
                        }
                }.frame(width: 230)
                Divider()
                if let entry = session.entry {
                    detail(entry)
                } else {
                    ContentUnavailableView.search(text: session.historyQuery)
                }
            }.padding(.horizontal, 16)
                .sheet(item: $rerun) { item in ProcessSheet(session: session, source: item.rawText) }
        }
    }
    private var welcome: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            WaveArt(meter: session.voice, live: session.listening).frame(
                minHeight: 95, idealHeight: 150, maxHeight: 175)
            Text(session.active ? LocalizedStringKey(session.phase) : "Ready to dictate").font(
                .system(size: 26, weight: .semibold, design: .rounded))
            if session.active {
                Text(session.config.mode.displayName).foregroundStyle(.secondary)
            } else if let shortcut = session.config.dictationShortcuts.last, shortcut.key != "none" {
                HStack(spacing: 6) {
                    Text(session.config.toggleHotkeyMode == .hold ? LocalizedStringKey("Hold") : "Press")
                    KeyCap(shortcut.display)
                    Text("to dictate in any app.")
                }.foregroundStyle(.secondary)
            } else {
                Text("Your dictations will appear here.").foregroundStyle(.secondary)
            }
            RecordButton(session: session, large: true).padding(.top, 10)
            if session.active { Button("Cancel", action: session.cancel).buttonStyle(.borderless) }
            Spacer(minLength: 12)
            Spacer(minLength: 0).frame(maxHeight: 42)
        }.frame(maxWidth: .infinity)
    }
    private func detail(_ entry: Entry) -> some View {
        let text = session.raw || !entry.ok ? entry.rawText : entry.finalText
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Text", selection: $session.raw) {
                    Text("Processed").tag(false)
                    Text("Raw").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 185).disabled(!entry.ok)
                Spacer()
                Button {
                    session.updateLedger { $0.history.removeAll { $0.id == entry.id } }
                } label: {
                    Image(systemName: "trash")
                }.help("Delete").buttonStyle(.borderless)
            }
            if !entry.ok { Text(entry.error.localized).foregroundStyle(.orange) }
            ScrollView {
                Text(text).font(.system(size: 16)).lineSpacing(5).textSelection(.enabled).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            if let date = try? Date(entry.timestamp, strategy: .iso8601) {
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Text(
                "\(entry.transcriptionBackend) → \(entry.postProcessBackend)  ·  \(entry.language)  ·  \(Double(entry.durationMs)/1000,specifier:"%.1f") s  ·  \(entry.usages.reduce(0){$0+$1.totalTokens}) tokens"
            )
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button {
                    session.copy(text)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }.buttonStyle(.borderedProminent)
                Button {
                    rerun = entry
                } label: {
                    Label("Re-run", systemImage: "arrow.clockwise")
                }.disabled(session.active)
            }
        }.padding(.horizontal, 23).padding(.vertical, 5)
    }
}

struct ProcessSheet: View {
    @ObservedObject var session: Session
    let source: String
    @Environment(\.dismiss) var dismiss
    @State private var draft = ""
    @State private var mode = ""
    @State private var post = "none"
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text((source.isEmpty ? "Test prompt" : "Re-run dictation").localized).font(.title2.bold())
            HStack {
                Picker("Mode", selection: $mode) {
                    ForEach(session.config.modes) { Text($0.displayName).tag($0.id) }
                }
                ValuePicker("Processor", values: Config.post, selection: $post)
            }
            TextEditor(text: $draft).font(.body).padding(7).surface(9)
            if post == "none" { Text("Only vocabulary replacements will be applied.").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Process") {
                    var c = session.config
                    c.postProcessBackend = post
                    c.activeModeId = mode
                    dismiss()
                    session.submit(.text(draft), config: c)
                }.keyboardShortcut(.defaultAction).disabled(draft.trimmed.isEmpty || session.active)
            }
        }.padding(24).frame(width: 560, height: 340)
            .onAppear {
                mode = session.config.activeModeId
                draft = source
                post = session.config.combined ? session.config.transcriptionBackend : session.config.postProcessBackend
            }
    }
}

struct HelpView: View {
    @ObservedObject var session: Session
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Keyboard shortcuts").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 14) {
                ForEach(session.config.dictationShortcuts.indices, id: \.self) { i in
                    let item = session.config.dictationShortcuts[i]
                    if item.key != "none" {
                        shortcut(item.mode == .hold ? "Hold to talk" : "Toggle recording", item.display)
                    }
                }
                shortcut("Open Vox", Shortcut(session.config.openHotkey)?.display ?? "Off")
                shortcut("Dictate in Vox", "Space  /  ⌃R")
                shortcut("Cancel", "Esc")
                shortcut("Switch sections", "1 – 5")
                shortcut("Select transcript", "↑  ↓")
                shortcut("Copy transcript", "C")
                shortcut("Settings", "⌘,")
                shortcut("Quit", "⌘Q")
            }
            Text("Set Hold or Toggle for each shortcut in Settings.").foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 420)
    }
    func shortcut(_ title: LocalizedStringKey, _ key: String) -> some View {
        GridRow {
            Text(title)
            KeyCap(key)
        }
    }
}
