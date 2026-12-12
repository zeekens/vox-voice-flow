import CryptoKit
import Foundation

// A catalog entry is only a candidate. The picker receives a model only after
// the same request and response decoder used by dictation have both succeeded.
struct ModelProbe {
    struct Scope: Equatable {
        let provider: String
        let endpoint: String
        let audio: Bool
        let text: Bool

        init(_ provider: String, config: Config) {
            self.provider = provider
            endpoint = provider == "openai" ? config.openaiBaseUrl.trimmed : WebService.gemini
            text = provider == "gemini" && config.postProcessBackend == "gemini"
            audio = !text || config.transcriptionBackend == "gemini"
        }
    }

    // Keep only a fingerprint while waiting for confirmation or showing results.
    struct Credential: Equatable {
        private let digest: SHA256.Digest
        init(_ key: String) { digest = SHA256.hash(data: Data(key.utf8)) }
        func matches(_ key: String?) -> Bool { key.map(Self.init) == self }
        static var changedMessage: String { "The API key changed. Probe again before testing models.".localized }
    }

    struct Report {
        let scope: Scope
        let credential: Credential
        let models: [String]
        let tested: Int
        let unavailable: Int
    }

    let scope: Scope
    let credential: Credential
    let candidates: [String]
    var requestLimit: Int { candidates.count * (scope.audio && scope.text ? 2 : 1) }

    func report(models: [String], unavailable: Int) -> Report {
        Report(scope: scope, credential: credential, models: models, tested: candidates.count, unavailable: unavailable)
    }

    static func discover(_ provider: String, using service: WebService) async throws -> ModelProbe {
        let scope = Scope(provider, config: service.config)
        let token = try service.apiKey(provider)
        var catalogService = service
        catalogService.key = { _ in token }
        let json = try await catalogService.catalog(provider)
        let current = provider == "gemini" ? service.config.geminiModel : service.config.openaiModel
        let names = candidates(json, scope: scope, current: current)
        return ModelProbe(scope: scope, credential: Credential(token), candidates: names)
    }

    private enum Family: Int, CaseIterable {
        case transcribe, mini, whisper, diarize, otherSpeech
        case flashLite, flash, general
    }

    private static func components(_ id: String) -> Set<Substring> {
        Set(id.lowercased().split { !$0.isLetter && !$0.isNumber })
    }

    private static func family(_ item: JSON, name: String, scope: Scope) -> Family? {
        // Exclude Pro before ranking, including a saved ID or an alias of a Pro model.
        // Match a whole component so names such as "flash-production" still work.
        let parts = components(name)
        let excluded: Set<Substring> = ["pro", "live", "realtime", "tts", "embedding", "image", "audio", "streaming"]
        guard !name.isEmpty, name.count <= 200,
            name.allSatisfy({ $0.isLetter || $0.isNumber || "-._/:".contains($0) }),
            parts.isDisjoint(with: excluded), components(item.string("baseModelId")).isDisjoint(with: excluded)
        else { return nil }

        if scope.provider == "openai" {
            if name.contains("transcribe") {
                if parts.contains("diarize") { return .diarize }
                return parts.contains("mini") ? .mini : .transcribe
            }
            if name.contains("whisper") { return .whisper }
            if parts.contains("asr") || parts.contains("stt") {
                return .otherSpeech
            }
            return nil
        }

        guard name.hasPrefix("gemini-"), !name.contains("/"), !name.contains(":"),
            let methods = item["supportedGenerationMethods"] as? [String], methods.contains("generateContent"),
            parts.isDisjoint(with: ["imagen", "veo", "banana", "omni", "robotics", "computer", "customtools", "argon"])
        else { return nil }
        // Some catalogs provide explicit modalities, others only list methods.
        if let values = (item["inputModalities"] ?? item["supportedInputModalities"]) as? [String] {
            let inputs = Set(values.map { $0.uppercased() })
            if scope.audio && !inputs.contains("AUDIO") || scope.text && !inputs.contains("TEXT") { return nil }
        }
        if let values = (item["outputModalities"] ?? item["supportedOutputModalities"]) as? [String],
            !values.contains(where: { $0.uppercased() == "TEXT" })
        {
            return nil
        }
        if parts.contains("transcribe") { return scope.text ? nil : .transcribe }
        if parts.contains("flash") { return parts.contains("lite") ? .flashLite : .flash }
        if !parts.isDisjoint(with: ["hydrogen", "neon", "carbon"]) { return .general }
        return nil
    }

    static func candidates(_ json: JSON, scope: Scope, current: String = "") -> [String] {
        let google = scope.provider == "gemini"
        var buckets = [Family: [String]]()
        var seen = Set<String>()
        for item in json.objects(google ? "models" : "data") {
            var id = item.string(google ? "name" : "id").trimmed
            if google && id.hasPrefix("models/") { id.removeFirst(7) }
            let name = id.lowercased()
            guard let family = family(item, name: name, scope: scope), seen.insert(name).inserted else { continue }
            buckets[family, default: []].append(id)
        }

        // Match the Windows short list. Prefer stable names over snapshots,
        // and always test the saved model if the catalog still supports it.
        let saved = current.trimmed.lowercased()
        let known = [
            "gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1", "gpt-4o-transcribe-diarize",
        ]
        func rank(_ name: String) -> Int {
            if let index = known.firstIndex(of: name) { return index }
            if name.contains("-hydrogen") { return 5 }
            if name.contains("-neon") { return 6 }
            return 7
        }
        var result = [String]()
        for family in Family.allCases {
            guard let group = buckets[family] else { continue }
            let hasVersion = group.contains { !$0.lowercased().hasSuffix("-latest") }
            let choices = group.compactMap { id -> (id: String, base: String, tier: Int)? in
                let name = id.lowercased()
                if name != saved && hasVersion && name.hasSuffix("-latest") { return nil }
                let base = name.replacingOccurrences(
                    of: #"-(preview(-[0-9]+)*|[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{3})$"#,
                    with: "", options: .regularExpression)
                if name == saved { return (id, base, 0) }
                if name == base { return (id, base, 1) }
                return (id, base, name == base + "-preview" ? 2 : 3)
            }.sorted { lhs, rhs in
                if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
                if rank(lhs.base) != rank(rhs.base) { return rank(lhs.base) < rank(rhs.base) }
                return lhs.id.compare(rhs.id, options: [.numeric, .caseInsensitive]) == .orderedDescending
            }
            var selected = Set<String>()
            for choice in choices where selected.insert(choice.base).inserted {
                result.append(choice.id)
                if selected.count == 2 { break }
            }
        }
        return result
    }
}

extension ModelProbe {
    private enum Check { case passed, rejected, unavailable }

    // Use fixed, synthetic input only. Never pass user audio, custom prompts,
    // replacements, vocabulary, clipboard contents or history to a probe.
    private static func sample(in dir: URL) async throws -> URL {
        let file = dir.appending(path: "probe.wav")
        _ = try await Commands.run(
            "/usr/bin/say",
            [
                "-v", "Samantha", "--file-format=WAVE", "--data-format=LEI16@16000", "-o", file.path,
                "Blue river seven.",
            ],
            in: dir, timeout: 10)
        _ = try Audio.inspect(file)
        return file
    }

    private static func matches(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return words == ["blue", "river", "seven"] || words == ["blue", "river", "7"]
    }

    private func check(_ name: String, audio: URL?, using service: WebService) async throws -> Check {
        var test = service
        test.config.openaiModel = name
        test.config.geminiModel = name
        do {
            try Task.checkCancellation()
            if let audio {
                let out: Output
                if scope.provider == "openai" {
                    out = try await test.openAI(audio, duration: 1)
                } else {
                    out = try await test.gemini("Transcribe the audio. Return only the spoken words.", file: audio)
                }
                guard Self.matches(out.text) else { return .rejected }
            }
            if scope.text {
                let out = try await test.gemini("Return only these words, in lower case: BLUE RIVER SEVEN")
                guard Self.matches(out.text) else { return .rejected }
            }
            return .passed
        } catch {
            try Task.checkCancellation()
            if let failure = error as? WebService.HTTPFailure {
                switch failure.status {
                case 400, 404, 405, 415, 422: return .rejected
                case 401: throw failure
                default: return .unavailable
                }
            }
            return error is VoxError ? .rejected : .unavailable
        }
    }

    func verify(
        using service: WebService, store: Store = .main, progress: @escaping @MainActor (Int) -> Void = { _ in }
    ) async throws -> Report {
        guard scope == Scope(scope.provider, config: service.config) else { throw CancellationError() }
        guard !candidates.isEmpty else { return report(models: [], unavailable: 0) }
        guard let token = service.key(scope.provider), credential.matches(token) else {
            throw VoxError(Credential.changedMessage)
        }
        let dir = try store.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = scope.audio ? try await Self.sample(in: dir) : nil
        var clean = Config()
        clean.openaiBaseUrl = scope.endpoint
        clean.vocabularyTerms = ["Vox"]
        clean.replacements = []
        let test = WebService(config: clean, session: service.session, key: { _ in token }, timeout: 15)
        var results = [String: Check]()
        try await withThrowingTaskGroup(of: (String, Check).self) { group in
            var queue = candidates.makeIterator()
            func enqueue() {
                if let name = queue.next() {
                    group.addTask { (name, try await check(name, audio: audio, using: test)) }
                }
            }
            enqueue()
            enqueue()
            while let (name, result) = try await group.next() {
                try Task.checkCancellation()
                results[name] = result
                await progress(results.count)
                enqueue()
            }
        }
        try Task.checkCancellation()
        return report(
            models: candidates.filter { results[$0] == .passed },
            unavailable: results.values.filter { $0 == .unavailable }.count)
    }
}
