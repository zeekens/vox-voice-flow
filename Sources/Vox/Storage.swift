import Darwin
import Foundation
import Security

struct Store {
    static let main = Store()
    let configRoot: URL
    let dataRoot: URL
    let runtime: URL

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
    }

    func scratch() throws -> URL {
        let url = runtime.appending(path: UUID().uuidString)
        try Store.prepare(url)
        return url
    }

    private func read<T: Codable>(_ file: URL, or empty: T) throws -> T {
        guard FileManager.default.fileExists(atPath: file.path) else { return empty }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
    }
    private func update<T: Codable>(_ file: URL, or empty: T, _ change: (inout T) throws -> Void) throws -> T {
        try Store.prepare(file.deletingLastPathComponent())
        let fd = open(file.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw VoxError("Cannot open the data lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw VoxError("Cannot lock Vox data.") }
        var state = try read(file, or: empty)
        try change(&state)
        let data = try JSONEncoder().encode(state)
        let temp = file.deletingLastPathComponent().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw VoxError("Cannot create private data file.")
        }
        try data.write(to: temp)
        guard rename(temp.path, file.path) == 0 else { throw VoxError("Cannot save \(file.lastPathComponent).") }
        return state
    }

    private var configFile: URL { configRoot.appending(path: "config.json") }
    private var ledgerFile: URL { dataRoot.appending(path: "ledger.json") }
    func config() throws -> Config { try read(configFile, or: Config()) }
    func ledger() throws -> Ledger { try read(ledgerFile, or: Ledger()) }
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
    @discardableResult func record(_ edit: (inout Ledger) -> Void) throws -> Ledger {
        try update(ledgerFile, or: Ledger(), edit)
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
