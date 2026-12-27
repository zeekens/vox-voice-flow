import SwiftUI

struct ModesView: View {
    @ObservedObject var session: Session
    @State private var draft = Mode.defaults[0]
    @State private var original: Mode?
    @State private var confirm = false
    var body: some View {
        HStack(spacing: 0) {
            VStack {
                List(session.config.modes) { mode in
                    Button {
                        edit(mode)
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: mode.symbol).frame(width: 17)
                            Text(mode.displayName).lineLimit(1)
                            Spacer()
                            if mode.id == session.config.activeModeId {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.iris)
                            }
                        }.padding(.horizontal, 10).frame(height: 36)
                            .background(
                                mode.id == draft.id ? Color.iris.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9)
                            ).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.plain).scrollContentBackground(.hidden)
                Button {
                    edit(Mode(id: "", name: "", prompt: ""))
                } label: {
                    Label("New mode", systemImage: "plus")
                }
            }.frame(width: 223)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("Mode name").font(.headline)
                TextField("Mode name", text: $draft.name).textFieldStyle(.roundedBorder)
                Text("Instructions").font(.headline)
                TextEditor(text: $draft.prompt).font(.body).scrollContentBackground(.hidden).padding(9).surface(9)
                if session.config.postProcessBackend == "none" && !session.config.combined {
                    Text(
                        "To apply mode instructions, choose a post-processor in Settings or use Gemini API or Antigravity CLI for speech recognition."
                    ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if draft.builtin {
                        Button("Reset") { if let m = Mode.defaults.first(where: { $0.id == draft.id }) { draft = m } }
                    } else if !draft.id.isEmpty {
                        Button("Delete", role: .destructive) { confirm = true }.confirmationDialog(
                            "Delete mode?", isPresented: $confirm
                        ) {
                            Button("Delete mode", role: .destructive) {
                                var c = session.config
                                c.modes.removeAll { $0.id == draft.id }
                                if c.activeModeId == draft.id { c.activeModeId = "clean" }
                                if session.saveConfig(c) { edit(session.config.mode) }
                            }
                        }
                    }
                    Spacer()
                    Button("Set active") { session.config.activeModeId = draft.id }.disabled(
                        draft.id.isEmpty || draft.id == session.config.activeModeId)
                    Button("Save mode", action: save).buttonStyle(.borderedProminent).disabled(
                        draft.name.trimmed.isEmpty || draft.prompt.trimmed.isEmpty || original == draft)
                }
                Button("Test prompt…") {
                    var c = session.config
                    c.activeModeId = draft.id
                    if session.saveConfig(c) { session.testDialog = true }
                }
                .disabled(draft.id.isEmpty || draft != original || session.active)
            }.padding(.horizontal, 24)
        }.padding(.horizontal, 15).padding(.bottom, 26).onAppear { edit(session.config.mode) }
    }
    func edit(_ m: Mode) {
        original = m
        draft = m
    }
    func save() {
        var c = session.config
        var mode = draft
        mode.name = mode.name.trimmed
        mode.prompt = mode.prompt.trimmed
        if let i = c.modes.firstIndex(where: { $0.id == mode.id }) {
            c.modes[i] = mode
        } else {
            let slug = mode.name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
            mode.id = slug.isEmpty ? "mode" : slug
            if c.modes.contains(where: { $0.id == mode.id }) {
                mode.id += "-" + UUID().uuidString.prefix(6)
            }
            c.modes.append(mode)
        }
        guard session.saveConfig(c) else { return }
        edit(mode)
        session.report("Mode saved")
    }
}

struct VocabularyView: View {
    @ObservedObject var session: Session
    @State private var word = ""
    @State private var from = ""
    @State private var to = ""
    @State private var sensitive = false
    var body: some View {
        Form {
            Section("Recognized terms") {
                Text("Help speech recognition spell names and technical terms.").foregroundStyle(.secondary)
                HStack {
                    TextField("Add word or name", text: $word).onSubmit(add)
                    Button("Add", action: add).disabled(!validWord)
                }
                ForEach(session.config.vocabularyTerms, id: \.self) { value in
                    HStack {
                        Text(value)
                        Spacer()
                        remove { session.config.vocabularyTerms.removeAll { $0 == value } }
                    }
                }
            }
            Section("Word replacements") {
                Text(
                    "Rules run in order after transcription and formatting. Leave the replacement empty to delete a phrase."
                ).foregroundStyle(.secondary)
                HStack {
                    TextField("Heard phrase", text: $from)
                    Image(systemName: "arrow.right")
                    TextField("Replace with", text: $to)
                    Button("Add rule") {
                        var c = session.config
                        c.replacements.append(Rule(from: from.trimmed, to: to, caseSensitive: sensitive))
                        guard session.saveConfig(c) else { return }
                        from = ""
                        to = ""
                    }.disabled(from.trimmed.isEmpty)
                }
                Toggle("Case sensitive", isOn: $sensitive)
                ForEach(Array(session.config.replacements.enumerated()), id: \.offset) { i, rule in
                    HStack {
                        Text(rule.from)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(rule.to.isEmpty ? "∅" : rule.to).fontWeight(.medium)
                        Spacer()
                        if rule.caseSensitive { Text("Aa").foregroundStyle(.secondary) }
                        remove { session.config.replacements.remove(at: i) }
                    }
                }
            }
        }.formStyle(.grouped)
    }
    var validWord: Bool {
        !word.trimmed.isEmpty
            && !session.config.vocabularyTerms.contains(where: { $0.lowercased() == word.trimmed.lowercased() })
    }
    func add() {
        if validWord {
            var c = session.config
            c.vocabularyTerms.append(word.trimmed)
            if session.saveConfig(c) { word = "" }
        }
    }
    func remove(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("Remove")
    }
}

struct UsageView: View {
    @ObservedObject var session: Session
    @State private var reset = false
    @State private var period = UsagePeriod.all
    var body: some View {
        TimelineView(.everyMinute) { _ in
            breakdown(session.usageReport(period))
        }
    }

    private func breakdown(_ report: UsageReport) -> some View {
        let t = report.total
        let cost = report.cost
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Usage period", selection: $period) {
                    ForEach(UsagePeriod.allCases, id: \.self) { Text($0.title.localized).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 470)
                HStack(spacing: 12) {
                    stat("Requests", t.requests.formatted())
                    stat("Total tokens", t.totalTokens.formatted())
                    stat("Audio", Duration.seconds(t.audioSeconds).formatted(.time(pattern: .minuteSecond)))
                    stat("Est. API spend (USD)", cost.display).help(cost.note)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Estimates use Probe rates. Providers determine actual charges.")
                    if cost.status == .partial { Text("Partial estimate").fontWeight(.medium) }
                    if !cost.detail.isEmpty { Text(cost.detail) }
                    if period != .all {
                        Text("Older usage recorded without per-call dates is included in All time.")
                    }
                }.font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text("Per-model breakdown").font(.headline)
                    Spacer()
                    Button("Reset usage…") { reset = true }.disabled(session.ledger.usage.isEmpty).confirmationDialog(
                        "Reset all usage statistics?", isPresented: $reset
                    ) {
                        Button("Reset usage", role: .destructive) { session.updateLedger { $0.resetUsage() } }
                    }
                }
                if report.models.isEmpty {
                    ContentUnavailableView(
                        period == .all ? "No requests yet" : "No requests in this period",
                        systemImage: "chart.bar",
                        description: Text(
                            period == .all ? "Run a dictation to see model usage." : "Choose another period."))
                }
                ForEach(report.models) { row in
                    let u = row.usage
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(u.model).font(.headline)
                            Text(row.backendLabel).foregroundStyle(.secondary)
                            Spacer()
                            if u.requests == 1 { Text("1 request") } else { Text("\(u.requests) requests") }
                            Text(row.cost.display).fontWeight(.semibold).monospacedDigit().help(row.cost.note)
                        }
                        ProgressView(value: Double(u.requests), total: Double(max(1, t.requests)))
                        Text(
                            "\(u.totalTokens) tokens  ·  \(u.inputTokens) in  ·  \(u.outputTokens) out  ·  \(u.audioSeconds,specifier:"%.1f") s"
                        )
                        Text("Audio tokens  \(u.audioInputTokens)     Text tokens  \(u.textInputTokens)").font(.caption)
                            .foregroundStyle(.secondary)
                        if let cached = u.cachedInputTokens, cached > 0 {
                            Text("Cached input tokens  \(cached)").font(.caption).foregroundStyle(.secondary)
                        }
                        if !row.cost.detail.isEmpty {
                            Text(row.cost.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(18).surface()
                }
                Text("Local recognition is counted by duration. Token counts are shown when reported by the provider.")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 28).padding(.bottom, 24)
        }
    }
    func stat(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.title.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18).surface()
    }
}
