import Darwin
import Foundation
import Security
import Synchronization

// Each Store keeps a single decoded snapshot. Compare the actual bytes under
// the existing writer lock, so a CLI edit or a same-size replacement always wins.
private final class JSONSnapshot<Value: Sendable>: Sendable {
    private let cached = Mutex<(data: Data, value: Value)?>(nil)

    func matching(_ data: Data) -> Value? {
        cached.withLock { snapshot in
            guard let snapshot, snapshot.data == data else { return nil }
            return snapshot.value
        }
    }

    func remember(_ value: Value, data: Data) {
        // Avoid keeping a second copy of unusually large imported histories.
        cached.withLock { $0 = data.count <= 8 * 1024 * 1024 ? (data, value) : nil }
    }

    func clear() { cached.withLock { $0 = nil } }
}

struct Store {
    static let main = Store()
    let configRoot: URL
    let dataRoot: URL
    let runtime: URL
    private let ledgerSnapshot = JSONSnapshot<Ledger>()

    init(root: URL? = nil, env: [String: String] = ProcessInfo.processInfo.environment) {
        let base = root ?? URL.applicationSupportDirectory.appending(path: "Vox")
        func dir(_ key: String) -> URL {
            if root == nil, let path = env[key], !path.isEmpty { return URL(filePath: path) }
            return base
        }
        configRoot = dir("VOX_CONFIG_DIR")
        dataRoot = dir("VOX_DATA_DIR")
        runtime = dir("VOX_RUNTIME_DIR").appending(path: "Runtime")
    }

    static func prepare(_ dir: URL) throws {
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A pre-existing directory may ignore the attributes above. Never
        // change permissions on a shared location supplied via VOX_*_DIR.
        let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw VoxError("Could not open the private Vox directory.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw VoxError("Use a private Vox directory owned by this user with permissions 0700.")
        }
    }

    func scratch() throws -> URL {
        try Store.prepare(runtime)
        let url = runtime.appending(path: UUID().uuidString)
        try Store.prepare(url)
        return url
    }

    private func read<T: Decodable & Sendable>(
        _ file: URL, or empty: T, snapshot: JSONSnapshot<T>? = nil
    ) throws -> T {
        guard FileManager.default.fileExists(atPath: file.path) else {
            snapshot?.clear()
            return empty
        }
        let data = try Data(contentsOf: file)
        if let cached = snapshot?.matching(data) { return cached }
        let decoded = try JSONDecoder().decode(T.self, from: data)
        snapshot?.remember(decoded, data: data)
        return decoded
    }
    private struct LockBusy: Error {}

    private func update<T: Codable & Sendable>(
        _ file: URL, or empty: T, snapshot: JSONSnapshot<T>? = nil, nonblocking: Bool = false,
        _ change: (inout T) throws -> Void
    ) throws -> T {
        try Store.prepare(file.deletingLastPathComponent())
        let fd = open(file.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw VoxError("Cannot open the data lock.") }
        defer { close(fd) }
        guard flock(fd, nonblocking ? LOCK_EX | LOCK_NB : LOCK_EX) == 0 else {
            if nonblocking && errno == EWOULDBLOCK { throw LockBusy() }
            throw VoxError("Cannot lock Vox data.")
        }
        var state = try read(file, or: empty, snapshot: snapshot)
        try change(&state)
        let data = try JSONEncoder().encode(state)
        let temp = file.deletingLastPathComponent().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw VoxError("Cannot create private data file.")
        }
        try data.write(to: temp)
        if nonblocking { try Task.checkCancellation() }
        guard rename(temp.path, file.path) == 0 else { throw VoxError("Cannot save \(file.lastPathComponent).") }
        snapshot?.remember(state, data: data)
        return state
    }

    private var configFile: URL { configRoot.appending(path: "config.json") }
    private var ledgerFile: URL { dataRoot.appending(path: "ledger.json") }
    func config() throws -> Config { try read(configFile, or: Config()) }
    func ledger() throws -> Ledger { try read(ledgerFile, or: Ledger(), snapshot: ledgerSnapshot) }

    // Read-only projections keep CLI status/history independent of thousands
    // of usage events. Only the full Ledger ever participates in a write.
    func history(limit: Int) throws -> HistoryPage {
        guard FileManager.default.fileExists(atPath: ledgerFile.path) else { return HistoryPage() }
        let decoder = JSONDecoder()
        decoder.userInfo[HistoryPage.limitKey] = max(0, limit)
        return try decoder.decode(HistoryPage.self, from: Data(contentsOf: ledgerFile))
    }

    func usageReport(_ period: UsagePeriod) throws -> UsageReport {
        let data = try read(ledgerFile, or: UsageData())
        return period.report(
            totals: data.usage, events: data.usageEvents ?? [], latestEvictedUsageMs: data.latestEvictedUsageMs)
    }

    private struct UsageData: Decodable {
        var usage = [Usage]()
        var usageEvents: [Usage]?
        var latestEvictedUsageMs: Int64?
    }

    struct HistoryPage: Decodable {
        fileprivate static let limitKey = CodingUserInfoKey(rawValue: "historyLimit")!
        private enum CodingKeys: CodingKey { case history }
        private(set) var count = 0
        private(set) var items = [Entry]()

        fileprivate init() {}
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            var history = try fields.nestedUnkeyedContainer(forKey: .history)
            let limit = decoder.userInfo[Self.limitKey] as? Int ?? 0
            // JSONDecoder exposes the array size without decoding each transcript.
            if let size = history.count {
                count = size
                for _ in 0..<min(size, limit) { items.append(try history.decode(Entry.self)) }
            } else {
                while !history.isAtEnd {
                    let entry = try history.decode(Entry.self)
                    if count < limit { items.append(entry) }
                    count += 1
                }
            }
        }
    }

    @discardableResult func configure(_ edit: (inout Config) throws -> Void) throws -> Config {
        try update(configFile, or: Config(), edit)
    }
    func saveChanges(from original: Config, to edited: Config) throws -> Config {
        try configure { latest in
            guard latest != original else {
                latest = edited
                return
            }
            // A CLI write reached disk before its reload notification. Merge only
            // the top-level preferences the UI changed, under the same file lock.
            func fields(_ value: Config) throws -> [String: NSObject] {
                let data = try JSONEncoder().encode(value)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: NSObject] else {
                    throw VoxError("Cannot merge Vox preferences.")
                }
                return object
            }
            let before = try fields(original)
            let after = try fields(edited)
            var merged = try fields(latest)
            for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
                merged[key] = after[key]
            }
            latest = try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: merged))
            if !latest.modes.contains(where: { $0.id == latest.activeModeId }) {
                latest.activeModeId = latest.mode.id
            }
        }
    }
    // A full ledger can take several frames to decode and rewrite. Avoid
    // blocking the UI or a cooperative executor thread on a competing CLI.
    @concurrent func append(_ entry: Entry) async throws -> Ledger {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            try Task.checkCancellation()
            do {
                return try update(ledgerFile, or: Ledger(), snapshot: ledgerSnapshot, nonblocking: true) {
                    $0.append(entry)
                }
            } catch is LockBusy {
                guard ContinuousClock.now < deadline else { throw VoxError("Cannot lock Vox data.") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    @discardableResult func record(_ edit: (inout Ledger) -> Void) throws -> Ledger {
        try update(ledgerFile, or: Ledger(), snapshot: ledgerSnapshot, edit)
    }
}

enum Diagnostic {
    static let secretNames = ["OPENAI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY", "CODEX_API_KEY", "AGY_API_KEY"]

    // Apply only to diagnostics. Never modify a user's actual transcript.
    static func redact(_ message: String, secrets: [String] = []) -> String {
        var safe = message
        let env = ProcessInfo.processInfo.environment
        for key in secrets + secretNames.compactMap({ env[$0] }) where key.count >= 6 {
            safe = safe.replacingOccurrences(of: key, with: "[REDACTED]")
        }
        for (pattern, replacement) in [
            (#"(?i)(\bBearer\s+)[^\s"'&,]+"#, "$1[REDACTED]"),
            (#"\b(?:sk-[a-zA-Z0-9_-]{8,}|AIza[a-zA-Z0-9_-]{16,})"#, "[REDACTED]"),
            (#"(?i)([?&](?:key|api[_-]?key|access_token)=)[^&\s"'#]+"#, "$1[REDACTED]"),
        ] {
            safe = safe.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return safe
    }
}

enum Keys {
    static func environment(_ provider: String) -> String? {
        let key = ProcessInfo.processInfo.environment[provider.uppercased() + "_API_KEY"]?.trimmed ?? ""
        return key.isEmpty ? nil : key
    }
    private static func query(_ provider: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "se.zeekens.Vox",
            kSecAttrAccount as String: provider,
        ]
    }
    static func read(_ provider: String) -> String? {
        if let key = environment(provider) { return key }
        var q = query(provider)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data else {
            return nil
        }
        return String(data: bytes, encoding: .utf8)
    }
    static func configured(_ provider: String) -> Bool {
        if environment(provider) != nil { return true }
        return SecItemCopyMatching(query(provider) as CFDictionary, nil) == errSecSuccess
    }
    static func save(_ provider: String, _ key: String) throws {
        let q = query(provider)
        let data = [kSecValueData as String: Data(key.trimmed.utf8)]
        var result: OSStatus
        if key.trimmed.isEmpty {
            result = SecItemDelete(q as CFDictionary)
            if result == errSecItemNotFound { return }
        } else {
            result = SecItemUpdate(q as CFDictionary, data as CFDictionary)
            if result == errSecItemNotFound {
                result = SecItemAdd(q.merging(data) { $1 } as CFDictionary, nil)
            }
        }
        guard result == errSecSuccess else { throw VoxError("Keychain error \(result).") }
    }
}
