import Foundation
import Network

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
        item.audioInputTokens =
            (details["audio_tokens"] ?? data["audio_tokens"] ?? data["audioInputTokens"]) as? Int ?? 0
        item.textInputTokens = (details["text_tokens"] ?? data["text_tokens"] ?? data["textInputTokens"]) as? Int ?? 0
        item.cachedInputTokens =
            (details["cached_tokens"] as? Int)
            ?? data.count(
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

    static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.urlCredentialStorage = nil
        options.httpCookieStorage = nil
        options.urlCache = nil
        return URLSession(configuration: options)
    }()
    static let maxReplyBytes = 10 * 1024 * 1024
    static let maxOpenAIAudioBytes = 25 * 1024 * 1024
    static let gemini = "https://generativelanguage.googleapis.com/v1beta/models"
    var config: Config
    var session = Self.session
    var key: (String) -> String? = Keys.read
    var timeout: TimeInterval = 60

    static func endpoint(_ path: String, models: Bool = false) throws -> URL {
        guard var parts = URLComponents(string: path.trimmed), let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.fragment == nil,
            parts.scheme?.lowercased() == "https" || (parts.scheme?.lowercased() == "http" && isLoopback(host))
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

    private static func isLoopback(_ host: String) -> Bool {
        if host.lowercased() == "localhost" { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 { return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127 }
        var ipv6 = in6_addr()
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return inet_pton(AF_INET6, literal, &ipv6) == 1
            && withUnsafeBytes(of: ipv6) { $0.dropLast().allSatisfy { $0 == 0 } && $0.last == 1 }
    }

    // Only warm the hosts selected for this recording. No HTTP request,
    // credential, prompt or audio is sent during the TLS handshake.
    static func warmupDestinations(_ config: Config) -> [URL] {
        var endpoints = [String]()
        if config.transcriptionBackend == "openai" { endpoints.append(config.openaiBaseUrl) }
        if config.transcriptionBackend == "gemini" || config.postProcessBackend == "gemini" {
            endpoints.append(gemini)
        }
        return endpoints.compactMap { try? endpoint($0) }.filter { $0.scheme?.lowercased() == "https" }
    }

    static func preconnect(_ config: Config) -> [NWConnection] {
        warmupDestinations(config).compactMap { url in
            guard let host = url.host(percentEncoded: false), let port = UInt16(exactly: url.port ?? 443),
                let service = NWEndpoint.Port(rawValue: port), port != 0
            else { return nil }
            let connection = NWConnection(host: NWEndpoint.Host(host), port: service, using: .tls)
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready, .failed, .waiting: connection?.cancel()
                default: break
                }
            }
            let queue = DispatchQueue.global(qos: .utility)
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 4) { [weak connection] in connection?.cancel() }
            return connection
        }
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
        do {
            let data = try await response(req, provider: provider)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? JSON else {
                throw VoxError("Unexpected \(provider) response.")
            }
            return json
        } catch let error as HTTPFailure {
            throw error
        } catch let error as URLError {
            try Task.checkCancellation()
            // Drop URLSession's failing URL and request metadata. A network
            // outage still counts as unavailable rather than a model rejection.
            throw URLError(error.code)
        } catch {
            try Task.checkCancellation()
            throw VoxError(Diagnostic.redact(error.localizedDescription, secrets: [token]))
        }
    }

    // Count each decoded byte once, even for compressed or chunked responses.
    // URLSession.data(for:) would buffer the full body before we could enforce a limit.
    func response(_ request: URLRequest, provider: String, limit: Int = maxReplyBytes) async throws -> Data {
        let (bytes, reply) = try await session.bytes(for: request, delegate: NoRedirect())
        defer { bytes.task.cancel() }
        guard let http = reply as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HTTPFailure(provider: provider, status: (reply as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let oversized = VoxError("The \(provider) response is too large.")
        guard reply.expectedContentLength <= limit else { throw oversized }
        var data = Data()
        if reply.expectedContentLength > 0 { data.reserveCapacity(Int(reply.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw oversized }
            data.append(byte)
        }
        return data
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

    private static func upload(_ file: URL, limit: Int, provider: String) throws -> Data {
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= limit else {
            throw VoxError("Audio exceeds \(provider)’s upload limit.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: size + 1), data.count == size else {
            throw VoxError("The audio file changed during upload preparation.")
        }
        return data
    }

    func openAI(_ file: URL, duration: Double) async throws -> Output {
        let model = try ModelID.checked(config.openaiModel)
        let endpoint = try Self.endpoint(config.openaiBaseUrl)
        let audio = try Self.upload(file, limit: Self.maxOpenAIAudioBytes, provider: "OpenAI")
        let boundary = UUID().uuidString
        var body = Data()
        func append(_ s: String) { body.append(contentsOf: s.utf8) }
        func field(_ key: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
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
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        let json = try await request(
            "openai", url: endpoint, body: body,
            type: "multipart/form-data; boundary=\(boundary)")
        let text = json.string("text")
        if Self.echo(text, hints: hints) { throw VoxError.silent }
        let reportedDuration = json["duration"] as? Double ?? 0
        var usage = Usage.tokens(
            json.object("usage"), backend: "openai", model: model,
            duration: reportedDuration > 0 ? reportedDuration : duration)
        usage.billing = Billing.forBackend("openai", config: config)
        return Output(text: text, usage: usage)
    }

    func gemini(_ prompt: String, file: URL? = nil, duration: Double = 0) async throws -> Output {
        var parts: [JSON] = [["text": prompt]]
        if let file {
            let audio = try Self.upload(file, limit: 14_999_999, provider: "Gemini")
            parts.append(["inlineData": ["mimeType": Self.mime(file), "data": audio.base64EncodedString()]])
        }
        let model = try ModelID.checked(config.geminiModel)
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
