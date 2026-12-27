import Foundation

enum Input {
    case audio(URL)
    case text(String)
}

struct Pipeline {
    let store: Store
    var useWorker = false
    var warmup: LocalSpeech.Warmup?
    init(store: Store = .main, useWorker: Bool = false) {
        self.store = store
        self.useWorker = useWorker
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return max(1, Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000))
    }

    static func clean(_ input: String) throws -> String {
        var s = input.trimmed
        let fence = String(repeating: "\u{60}", count: 3)
        if s.hasPrefix(fence), s.hasSuffix(fence), let newline = s.firstIndex(of: "\n") {
            s = String(s[newline...].dropLast(3)).trimmed
        }
        if s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") { s = String(s.dropFirst().dropLast()).trimmed }
        guard !s.isEmpty, s.lowercased() != "[no speech]" else { throw VoxError.silent }
        return s
    }

    private func agy(_ c: Config, text: String? = nil, audio: URL? = nil, duration: Double = 0, dir: URL) async throws
        -> Output
    {
        if useWorker, let reply = try await IPC.generate(c, text: text, file: audio, duration: duration) {
            return reply
        }
        return try await AgyWorker.shared.generate(
            config: c, text: text, audio: audio, duration: duration, scratch: dir)
    }

    func run(_ input: Input, config c: Config, onStage: @escaping @Sendable (String) -> Void = { _ in }) async throws
        -> Entry
    {
        let dir = try store.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let web = WebService(config: c)
        var entry = Entry(
            modeId: c.mode.id, modeName: c.mode.name, language: c.language,
            transcriptionBackend: c.transcriptionBackend, postProcessBackend: c.postProcessBackend)
        try Task.checkCancellation()
        var activeSeconds = 0.0
        switch input {
        case .audio(let file):
            onStage("Transcribing")
            let duration = try Audio.inspect(file)
            let started = ContinuousClock.now
            let result: Output
            switch c.transcriptionBackend {
            case "apple":
                let candidate = try await LocalSpeech.recognize(file, config: c, warmup: warmup)
                result = Output(
                    text: candidate.text,
                    usage: Usage(
                        backend: "apple", model: "Dictation · \(candidate.language)", audioSeconds: duration,
                        billing: Billing(path: .local)))
            case "openai", "gemini":
                let upload = (try? Audio.compact(file, in: dir, provider: c.transcriptionBackend)) ?? file
                try Task.checkCancellation()
                if c.transcriptionBackend == "openai" {
                    result = try await web.openAI(upload, duration: duration)
                } else {
                    result = try await web.gemini(c.prompt(), file: upload, duration: duration)
                }
            case "agy": result = try await agy(c, audio: file, duration: duration, dir: dir)
            case "custom", "superwhisper":
                result = try await Commands.custom(file, config: c, in: dir, duration: duration)
            default: throw VoxError("Unsupported speech backend.")
            }
            entry.rawText = try Self.clean(result.text)
            var usage = result.usage
            // Some imported formats can be transcribed remotely even when
            // Core Audio cannot measure the clip. Share one duration across stages.
            activeSeconds = duration > 0 ? duration : Usage.reportedSeconds(usage.audioSeconds, fallback: 0)
            entry.durationMs = Int(activeSeconds * 1000)
            usage.activeSeconds = activeSeconds
            usage.stage = .transcription
            usage.latencyMs = Self.elapsedMilliseconds(since: started)
            entry.usages.append(usage)
        case .text(let text):
            guard !text.trimmed.isEmpty else { throw VoxError("Enter text to process.") }
            entry.transcriptionBackend = "text"
            entry.rawText = text.trimmed
        }
        try Task.checkCancellation()
        var final = entry.rawText
        if c.postProcessBackend != "none" {
            onStage("Formatting")
            do {
                let started = ContinuousClock.now
                let output: Output
                switch c.postProcessBackend {
                case "gemini": output = try await web.gemini(c.prompt(text: final))
                case "apple":
                    output = Output(
                        text: try await LocalSpeech.format(final, config: c),
                        usage: Usage(backend: "apple", model: "Apple Intelligence", billing: Billing(path: .local)))
                case "agy": output = try await agy(c, text: final, dir: dir)
                case "codex": output = try await Commands.codex(c.prompt(text: final), model: c.codexModel, in: dir)
                default: throw VoxError("Unsupported post-processor.")
                }
                var usage = output.usage
                usage.activeSeconds = activeSeconds
                usage.stage = .postprocess
                usage.latencyMs = Self.elapsedMilliseconds(since: started)
                entry.usages.append(usage)
                final = try Self.clean(output.text)
            } catch {
                try Task.checkCancellation()
                // Preserve paid recognition results for a text-only retry.
                entry.error = Diagnostic.redact(error.localizedDescription)
                return entry
            }
        }
        try Task.checkCancellation()
        entry.finalText = c.rewrite(final)
        guard !entry.finalText.isEmpty else { throw VoxError.silent }
        return entry
    }
}
