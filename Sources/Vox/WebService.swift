import Foundation

typealias JSON = [String: Any]
extension Dictionary where Key == String, Value == Any {
    func string(_ name: String) -> String { self[name] as? String ?? "" }
    func object(_ name: String) -> JSON { self[name] as? JSON ?? [:] }
    func objects(_ name: String) -> [JSON] { self[name] as? [JSON] ?? [] }
    func count(_ names: String...) -> Int { names.lazy.compactMap { self[$0] as? Int }.first ?? 0 }
}
struct Output: Codable {
    var text: String
    var usage: Usage
}

extension Usage {
    static func tokens(_ data: JSON, backend: String, model: String, duration: Double = 0) -> Usage {
        var item = Usage(backend: backend, model: model)
        item.inputTokens = data.count(
            "input_tokens", "prompt_tokens", "promptTokenCount", "prompt_token_count", "inputTokens")
        item.outputTokens =
            data.count(
                "output_tokens", "completion_tokens", "candidatesTokenCount", "candidates_token_count", "outputTokens")
            + data.count("thoughtsTokenCount", "thoughts_token_count")
        item.totalTokens = data.count("total_tokens", "totalTokenCount", "total_token_count", "totalTokens")
        if item.totalTokens == 0 { item.totalTokens = item.inputTokens + item.outputTokens }
        let details = data.object("input_token_details")
        item.audioInputTokens = (details["audio_tokens"] ?? data["audio_tokens"] ?? data["audioInputTokens"]) as? Int ?? 0
        item.textInputTokens = (details["text_tokens"] ?? data["text_tokens"] ?? data["textInputTokens"]) as? Int ?? 0
        item.cachedInputTokens = (details["cached_tokens"] as? Int) ?? data.count(
            "cached_input_tokens", "cached_tokens", "cachedInputTokens", "cachedContentTokenCount",
            "cached_content_token_count")
        for part in data.objects("promptTokensDetails") + data.objects("prompt_tokens_details") {
            if part.string("modality") == "AUDIO" { item.audioInputTokens += part.count("tokenCount", "token_count") }
            if part.string("modality") == "TEXT" { item.textInputTokens += part.count("tokenCount", "token_count") }
        }
        if backend == "codex" { item.textInputTokens = max(0, item.inputTokens - (item.cachedInputTokens ?? 0)) }
        let reported = data["seconds"] as? Double ?? 0
        item.audioSeconds = reported > 0 ? reported : duration
        return item
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct WebService {
    struct HTTPFailure: LocalizedError {
        let provider: String
        let status: Int
        var errorDescription: String? {
            "\(provider) request failed (HTTP \(status)). Check the endpoint, model, key and quota."
        }
    }

    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    static let gemini = "https://generativelanguage.googleapis.com/v1beta/models"
    var config: Config
    var session = Self.session
    var key: (String) -> String? = Keys.read
    var timeout: TimeInterval = 60

    static func endpoint(_ path: String, models: Bool = false) throws -> URL {
        guard var parts = URLComponents(string: path.trimmed), let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.fragment == nil,
            parts.scheme == "https" || (parts.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host))
        else { throw VoxError("Use an HTTPS transcription URL or an HTTP loopback server.") }
        if models {
            var route = parts.path
            if route.hasSuffix("/") { route.removeLast() }
            for suffix in ["/audio/transcriptions", "/audio/translations", "/transcriptions"]
            where route.hasSuffix(suffix) {
                route.removeLast(suffix.count)
                break
            }
            if !route.hasSuffix("/models") { route += "/models" }
            parts.path = route
            parts.query = nil
        }
        guard let url = parts.url else { throw VoxError("Invalid service URL.") }
        return url
    }

    func apiKey(_ provider: String) throws -> String {
        guard let token = key(provider), !token.isEmpty else {
            throw VoxError("Add an API key in Settings → \(Config.labels[provider] ?? provider).")
        }
        return token
    }

    private func request(_ provider: String, url: URL, body: Data? = nil, type: String = "application/json")
        async throws -> JSON
    {
        let token = try apiKey(provider)
        var req = URLRequest(url: url, timeoutInterval: timeout)
        if provider == "gemini" {
            req.setValue(token, forHTTPHeaderField: "x-goog-api-key")
        } else {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpMethod = "POST"
            req.setValue(type, forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        try Task.checkCancellation()
        let (data, reply) = try await session.data(for: req)
        guard let http = reply as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (reply as? HTTPURLResponse)?.statusCode ?? 0
            throw HTTPFailure(provider: provider, status: code)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw VoxError("Unexpected \(provider) response.")
        }
        return json
    }

    func catalog(_ provider: String) async throws -> JSON {
        switch provider {
        case "openai":
            return try await request(provider, url: Self.endpoint(config.openaiBaseUrl, models: true))
        case "gemini":
            let base = try Self.endpoint(Self.gemini).appending(queryItems: [.init(name: "pageSize", value: "1000")])
            var items = [JSON]()
            var pages = Set<String>()
            var url = base
            while true {
                let page = try await request(provider, url: url)
                items += page.objects("models")
                let token = page.string("nextPageToken")
                guard !token.isEmpty else { return ["models": items] }
                guard pages.insert(token).inserted, pages.count < 20 else {
                    throw VoxError("Unexpected Gemini pagination.")
                }
                url = base.appending(queryItems: [.init(name: "pageToken", value: token)])
            }
        default: throw VoxError("Choose openai or gemini.")
        }
    }

    static func mime(_ file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        case "m4a", "mp4": "audio/mp4"
        case "ogg", "opus": "audio/ogg"
        case "flac": "audio/flac"
        case "aac": "audio/aac"
        case "webm": "audio/webm"
        default: "audio/aiff"
        }
    }
    static func echo(_ text: String, hints: [String]) -> Bool {
        guard hints.count >= 2 else { return false }
        func words(_ input: String) -> [Substring] {
            input.lowercased().split { !$0.isLetter && !$0.isNumber }
        }
        let heard = words(text)
        let terms = words(hints.joined(separator: " "))
        let known = Set(terms)
        return !terms.isEmpty
            && (heard == terms || (heard.count >= min(3, terms.count) && heard.allSatisfy(known.contains)))
    }

    func openAI(_ file: URL, duration: Double) async throws -> Output {
        let boundary = UUID().uuidString
        var body = Data()
        func append(_ s: String) { body.append(contentsOf: s.utf8) }
        func field(_ key: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        let model = config.openaiModel.trimmed
        field("model", model)
        field("response_format", "json")
        if config.language != "auto" { field("language", config.language) }
        let hints = model.contains("diarize") ? [] : config.hints
        if !hints.isEmpty { field("prompt", hints.joined(separator: ", ")) }
        if model.contains("diarize") { field("chunking_strategy", "auto") }
        let ext = file.pathExtension.filter { $0.isLetter || $0.isNumber }
        append(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.\(ext)\"\r\nContent-Type: \(Self.mime(file))\r\n\r\n"
        )
        body.append(try Data(contentsOf: file, options: .mappedIfSafe))
        append("\r\n--\(boundary)--\r\n")
        let json = try await request(
            "openai", url: Self.endpoint(config.openaiBaseUrl), body: body,
            type: "multipart/form-data; boundary=\(boundary)")
        let text = json.string("text")
        if Self.echo(text, hints: hints) { throw VoxError.silent }
        let reportedDuration = json["duration"] as? Double ?? 0
        var usage = Usage.tokens(
            json.object("usage"), backend: "openai", model: model, duration: reportedDuration > 0 ? reportedDuration : duration)
        usage.billing = Billing.forBackend("openai", config: config)
        return Output(text: text, usage: usage)
    }

    func gemini(_ prompt: String, file: URL? = nil, duration: Double = 0) async throws -> Output {
        var parts: [JSON] = [["text": prompt]]
        if let file {
            let audio = try Data(contentsOf: file, options: .mappedIfSafe)
            guard audio.count < 15_000_000 else { throw VoxError("Audio exceeds Gemini’s inline upload limit.") }
            parts.append(["inlineData": ["mimeType": Self.mime(file), "data": audio.base64EncodedString()]])
        }
        let model = config.geminiModel.trimmed
        guard !model.isEmpty, model.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) }) else {
            throw VoxError("Invalid Gemini model.")
        }
        let body = try JSONSerialization.data(withJSONObject: ["contents": [["parts": parts]]])
        let json = try await request(
            "gemini", url: Self.endpoint(Self.gemini + "/" + model + ":generateContent"), body: body)
        guard let candidate = json.objects("candidates").first else {
            throw VoxError("Gemini returned no result.")
        }
        let reason = (candidate["finishReason"] ?? candidate["finish_reason"]) as? String
        if reason == "MAX_TOKENS" {
            throw VoxError("Gemini reached its output limit. Try a shorter dictation.")
        }
        guard reason == "STOP" else {
            throw VoxError("Gemini did not return a complete result.")
        }
        let result = candidate.object("content").objects("parts")
        let text = result.filter { $0["thought"] as? Bool != true }.map { $0.string("text") }.joined()
        let details = json["usageMetadata"] as? JSON ?? json.object("usage_metadata")
        var usage = Usage.tokens(details, backend: "gemini", model: model, duration: duration)
        usage.audioSeconds = file == nil ? 0 : duration
        usage.billing = Billing.forBackend("gemini", config: config)
        return Output(text: text, usage: usage)
    }
}
