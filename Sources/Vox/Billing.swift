import Darwin
import Foundation

enum BillingPath: String, Codable {
    case meteredAPI = "metered_api"
    case subscription = "cli_subscription"
    case local, unknown
}

struct Billing: Codable, Equatable {
    var path: BillingPath
    var provider: String?

    static let unknown = Billing(path: .unknown)

    static func forBackend(
        _ backend: String, config: Config,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Billing {
        switch backend {
        case "openai": Billing(path: endpoint(config.openaiBaseUrl, provider: "openai"), provider: "openai")
        case "gemini": Billing(path: endpoint(WebService.gemini, provider: "gemini"), provider: "gemini")
        case "apple", "superwhisper": Billing(path: .local)
        case "codex": Billing(path: codex(environment, home: home), provider: "openai")
        case "agy": Billing(path: antigravity(environment, home: home), provider: "gemini")
        default: .unknown
        }
    }

    static func endpoint(_ address: String, provider: String) -> BillingPath {
        let address = address.trimmed
        if address.isEmpty { return .meteredAPI }
        let url = address == "::1" ? "http://[::1]" : address.contains("://") ? address : "https://\(address)"
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased(), !host.isEmpty,
            parts.user == nil, parts.password == nil, ["http", "https"].contains(parts.scheme?.lowercased() ?? "")
        else { return .unknown }
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        let ipv6Loopback =
            inet_pton(AF_INET6, name, &ipv6) == 1
            && withUnsafeBytes(of: ipv6) { $0.dropLast().allSatisfy { $0 == 0 } && $0.last == 1 }
        if ["localhost", "0.0.0.0", "::"].contains(name) || name.hasSuffix(".local") || name.hasSuffix(".localhost")
            || (inet_pton(AF_INET, name, &ipv4) == 1 && UInt32(bigEndian: ipv4.s_addr) >> 24 == 127)
            || ipv6Loopback
        {
            return .local
        }
        guard parts.scheme?.lowercased() == "https" else { return .unknown }
        let directHost =
            provider == "openai"
            ? name == "api.openai.com" || name.hasSuffix(".openai.com")
            : name == "generativelanguage.googleapis.com" || name.hasSuffix(".googleapis.com")
        return directHost ? .meteredAPI : .unknown
    }

    private static let apiModes: Set<String> = ["apikey", "api_key", "api-key"]
    private static let subscriptionModes: Set<String> = ["chatgpt", "oauth", "subscription", "cli_subscription"]

    private static func codex(_ env: [String: String], home: URL) -> BillingPath {
        if let base = nonempty(env["OPENAI_BASE_URL"]), endpoint(base, provider: "openai") != .meteredAPI {
            return endpoint(base, provider: "openai")
        }
        let folder = configFolder(env["CODEX_HOME"], home.appending(path: ".codex"))
        let settings = codexProvider(try? String(contentsOf: folder.appending(path: "config.toml"), encoding: .utf8))
        if let base = settings.baseURL, endpoint(base, provider: "openai") != .meteredAPI {
            return endpoint(base, provider: "openai")
        }
        if settings.name != "openai" {
            return ["oss", "local", "ollama", "lmstudio"].contains(settings.name) ? .local : .unknown
        }
        if nonempty(env["CODEX_API_KEY"]) != nil { return .meteredAPI }
        if let path = authFile(folder, keyNames: ["OPENAI_API_KEY"]) { return path }
        return nonempty(env["OPENAI_API_KEY"]) == nil ? .unknown : .meteredAPI
    }

    private static func antigravity(_ env: [String: String], home: URL) -> BillingPath {
        if nonempty(env["AGY_API_KEY"]) != nil { return .meteredAPI }
        if let mode = nonempty(env["AGY_AUTH_MODE"])?.lowercased() {
            if mode == "local" { return .local }
            return authMode(mode)
        }
        let folder = configFolder(env["AGY_HOME"], home.appending(path: ".agy"))
        if FileManager.default.fileExists(atPath: folder.appending(path: "auth.json").path) {
            return authFile(folder, keyNames: ["api_key", "AGY_API_KEY"]) ?? .unknown
        }
        guard nonempty(env["AGY_HOME"]) == nil else { return .unknown }
        let profile = home.appending(path: ".gemini/antigravity")
        for marker in ["antigravity_state.pbtxt", "installation_id"] {
            let values = try? profile.appending(path: marker).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true, (values?.fileSize ?? 0) > 0 { return .subscription }
        }
        return .unknown
    }

    private static func authMode(_ mode: String) -> BillingPath {
        if apiModes.contains(mode) { return .meteredAPI }
        if subscriptionModes.contains(mode) { return .subscription }
        return .unknown
    }

    private static func authFile(_ folder: URL, keyNames: [String]) -> BillingPath? {
        // Only classify the login. Credentials never enter the usage ledger or UI.
        guard let data = try? Data(contentsOf: folder.appending(path: "auth.json")),
            let auth = (try? JSONSerialization.jsonObject(with: data)) as? JSON
        else { return nil }
        if let mode = nonempty(auth["auth_mode"] as? String) { return authMode(mode.lowercased()) }
        if keyNames.contains(where: { nonempty(auth[$0] as? String) != nil }) { return .meteredAPI }
        if auth.object("tokens").values.contains(where: { nonempty($0 as? String) != nil }) { return .subscription }
        return nil
    }

    private static func codexProvider(_ toml: String?) -> (name: String, baseURL: String?) {
        var section = ""
        var provider = "openai"
        var urls = [String: String]()
        for raw in (toml ?? "").split(separator: "\n") {
            let line = String(raw).trimmed
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                section = String(line[line.index(after: line.startIndex)..<end]).trimmed.lowercased()
                continue
            }
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, !line.hasPrefix("#") else { continue }
            let rhs = String(pair[1]).trimmed
            guard let quote = rhs.first, quote == "\"" || quote == "'",
                let end = rhs.dropFirst().firstIndex(of: quote)
            else { continue }
            let value = String(rhs[rhs.index(after: rhs.startIndex)..<end]).trimmed
            let key = String(pair[0]).trimmed
            if section.isEmpty && key == "model_provider" && !value.isEmpty {
                provider = value.lowercased()
            } else if section.hasPrefix("model_providers.") && key == "base_url" {
                let name = section.dropFirst("model_providers.".count).trimmingCharacters(
                    in: CharacterSet(charactersIn: "\"'"))
                urls[name] = value
            }
        }
        return (provider, urls[provider])
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmed, !value.isEmpty else { return nil }
        return value
    }

    private static func configFolder(_ raw: String?, _ fallback: URL) -> URL {
        nonempty(raw).map { URL(filePath: ($0 as NSString).expandingTildeInPath) } ?? fallback
    }
}
