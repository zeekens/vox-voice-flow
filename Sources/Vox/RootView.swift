import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let iris = Color(red: 0.43, green: 0.32, blue: 0.94)
    static let aqua = Color(red: 0.08, green: 0.70, blue: 0.93)
    static let line = Color.primary.opacity(0.10)
    static let paper = Color(nsColor: .textBackgroundColor)
}
extension View {
    func surface(_ corner: CGFloat = 14) -> some View {
        background(Color.paper.opacity(0.66), in: RoundedRectangle(cornerRadius: corner))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(Color.line))
    }
}
struct KeyCap: View {
    var key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 12, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.1)))
    }
}
struct WaveArt: View {
    let meter: VoiceMeter
    var live: Bool
    var body: some View {
        let energy = live ? (0.25 + 1.5 * meter.level) : 1
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let scale = min(1, size.width / 380, size.height / 130)
            let paint = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.purple, .iris, .indigo, .aqua, .mint]),
                startPoint: CGPoint(x: center.x - 155 * scale, y: 0), endPoint: CGPoint(x: center.x + 155 * scale, y: 0)
            )
            let rect = CGRect(origin: .zero, size: size)
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(colors: [.iris.opacity(0.115), .iris.opacity(0)]), center: center, startRadius: 4,
                    endRadius: min(size.height / 2, 125 * scale)))
            for n in -29...29 {
                let t = Double(n)
                let x = center.x + t * 6.35 * scale
                let envelope = exp(-t * t / 165)
                let rhythm = pow(0.5 + 0.5 * cos(t * 0.75), 1.2)
                let h = min(
                    120,
                    4 + scale * energy
                        * (envelope * (32 + 60 * rhythm + 19 * cos(t * 2.7)) + 11 * pow(cos(t * 0.64), 2)
                            * exp(-t * t / 540)))
                let width = 3.8 * scale
                let box = CGRect(x: x - width / 2, y: center.y - h / 2, width: width, height: h)
                context.opacity = 1 - pow(abs(t) / 30, 2)
                context.fill(Path(roundedRect: box, cornerRadius: width / 2), with: paint)
            }
        }.frame(maxWidth: 430, maxHeight: 175).accessibilityHidden(true)
    }
}

struct RecordButton: View {
    @ObservedObject var session: Session
    var large = false
    var fullWidth = false
    var body: some View {
        Button(action: session.toggle) {
            HStack(spacing: 8) {
                Image(systemName: session.listening ? "stop.fill" : session.active ? "xmark" : "mic.fill")
                Text(session.listening ? "Stop recording".localized : (session.active ? "Cancel" : "Dictate").localized)
                    .lineLimit(1).minimumScaleFactor(0.75)
                if large && !session.active {
                    Text("Space").font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(
                        .white.opacity(0.17), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .font(.system(size: large ? 15 : 13, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, large ? 22 : 10).frame(height: large ? 42 : 32)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                LinearGradient(
                    colors: session.listening ? [.indigo, .aqua] : [.iris, .indigo], startPoint: .topLeading,
                    endPoint: .bottomTrailing), in: Capsule()
            )
            .shadow(color: (session.listening ? Color.aqua : Color.iris).opacity(0.2), radius: 6, y: 3)
            .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct RootView: View {
    @ObservedObject var session: Session
    @State private var hovered: Page?
    @Environment(\.colorScheme) var scheme
    var empty: Bool { session.page == .history && session.ledger.history.isEmpty }
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 206).background(.ultraThinMaterial)
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Text(LocalizedStringKey(session.page.rawValue)).font(
                        .system(size: 25, weight: .bold, design: .rounded))
                    if session.page == .history && !empty {
                        Text("\(session.ledger.history.count)").foregroundStyle(.secondary).font(.headline)
                    }
                    Spacer()
                    if session.page == .history {
                        Button(action: importAudio) { Label("Import audio", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.borderless).foregroundStyle(.primary).disabled(session.active)
                        Button {
                            session.testDialog = true
                        } label: {
                            Label("Test text", systemImage: "text.badge.plus")
                        }
                        .buttonStyle(.borderless).foregroundStyle(.primary).disabled(session.active)
                    }
                }.frame(height: 40).padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 16)
                if !session.message.isEmpty || session.active && !empty {
                    HStack {
                        Image(
                            systemName: session.isError
                                ? "exclamationmark.triangle.fill"
                                : session.active ? "waveform" : "checkmark.circle.fill")
                        Text((session.active ? session.phase : session.message).localized).lineLimit(3).textSelection(
                            .enabled)
                        Spacer()
                        if !session.active {
                            Button {
                                session.message = ""
                            } label: {
                                Image(systemName: "xmark")
                            }.buttonStyle(.plain)
                        }
                    }.foregroundStyle(session.isError ? Color.orange : Color.iris).padding(10).background(
                        .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10)
                    ).padding(.horizontal, 26).padding(.bottom, 10)
                }
                Group {
                    switch session.page {
                    case .history: HistoryView(session: session)
                    case .modes: ModesView(session: session)
                    case .vocabulary: VocabularyView(session: session)
                    case .settings: Preferences(session: session)
                    case .usage: UsageView(session: session)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if session.page == .history {
                    if session.config.postProcessBackend == "none", !session.config.combined,
                        !["clean", "verbatim"].contains(session.config.activeModeId)
                    {
                        Button {
                            session.page = .settings
                        } label: {
                            Label("Select a post-processor for this mode", systemImage: "info.circle")
                        }.buttonStyle(.borderless)
                    }
                    controls.padding(.horizontal, 26).padding(.bottom, 24).padding(.top, 12)
                }
            }.background(Color.paper.opacity(scheme == .dark ? 0.3 : 0.85))
        }
        .ignoresSafeArea().tint(Color.iris)
        .sheet(isPresented: $session.testDialog) { ProcessSheet(session: session, source: "") }
        .sheet(isPresented: $session.shortcuts) { HelpView(session: session) }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                LogoLightning(
                    listening: session.listening, busy: session.active && !session.listening, meter: session.voice
                )
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Vox").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(
                        session.listening
                            ? "\("Recording".localized) \(session.voice.time)"
                            : session.active ? session.phase.localized : "Ready".localized
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(session.active ? Color.iris : Color.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                }
            }.padding(.leading, 7).padding(.bottom, 8)
            HStack(spacing: 6) {
                RecordButton(session: session, fullWidth: true)
                if session.listening {
                    Button(action: session.cancel) {
                        Image(systemName: "xmark").frame(width: 30, height: 32)
                            .background(.primary.opacity(0.07), in: Capsule())
                    }.buttonStyle(.plain).accessibilityLabel("Cancel").help("Cancel")
                }
            }.frame(height: 32).padding(.bottom, 11)
            ForEach(Page.allCases) { page in
                let selected = session.page == page
                Button {
                    session.page = page
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: page.symbol).font(.system(size: 15, weight: .medium)).frame(width: 21)
                        Text(LocalizedStringKey(page.rawValue)).font(
                            .system(size: 14, weight: selected ? .semibold : .regular))
                        Spacer()
                    }.padding(.horizontal, 12).frame(height: 37)
                        .foregroundStyle(selected ? Color.iris : Color.primary.opacity(0.84))
                        .background(
                            selected ? Color.iris.opacity(0.13) : Color.primary.opacity(hovered == page ? 0.05 : 0),
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { inside in hovered = inside ? page : nil }
            }
            Spacer()
            Button {
                session.shortcuts = true
            } label: {
                Label("Shortcuts", systemImage: "keyboard").frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Divider().padding(.vertical, 7)
            Button {
                session.page = .settings
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.config.mode.displayName).font(.system(size: 12, weight: .semibold))
                    Text(pipelineSummary)
                    Text(shortcutSummary)
                }
                .font(.caption).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary).padding(8)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain)
                .help([session.config.mode.displayName, pipelineSummary, shortcutSummary].joined(separator: "\n"))
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("v\(version)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.leading, 8).padding(.top, 3)
            }
        }.padding(.horizontal, 13).padding(.top, 52).padding(.bottom, 21)
    }
    private var pipelineSummary: String {
        let config = session.config
        let backends = [config.transcriptionBackend, config.postProcessBackend].filter { $0 != "none" }
            .map { (Config.labels[$0] ?? $0).localized }.joined(separator: " → ")
        return backends + " · " + (Config.labels[config.language] ?? config.language).localized
    }

    private var shortcutSummary: String {
        session.config.dictationShortcuts.filter { $0.key != "none" }.map(\.display).joined(separator: " · ")
    }

    private var controls: some View {
        HStack(spacing: 20) {
            option("Mode", session.config.mode.symbol) {
                Picker("Mode", selection: $session.config.activeModeId) {
                    ForEach(session.config.modes) { Text($0.displayName).tag($0.id) }
                }
            }
            Divider().frame(height: 30)
            option("Language", "globe") {
                ValuePicker("Language", values: Config.languages, selection: $session.config.language)
            }
        }.padding(.horizontal, 20).frame(height: 72).surface(16).disabled(session.active)
    }
    func option<Content: View>(_ title: LocalizedStringKey, _ icon: String, @ViewBuilder menu: () -> Content)
        -> some View
    {
        HStack(spacing: 11) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Color.iris).frame(width: 34, height: 34)
                .background(Color.iris.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                menu().labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).tint(.primary).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .wav, .mp3, .aiff]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { session.submit(.audio(url), config: session.config) }
    }
}
