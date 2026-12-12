import Darwin
import Foundation

// A private, per-user Unix socket coordinates the menu bar, CLI and window.
// Each connection carries one newline-terminated request and reply.
final class IPC {
    static var path: String { Store.main.runtime.appending(path: "vox.sock").path }
    private var listener: DispatchSourceRead?
    private var lock: Int32 = -1
    private let queue = DispatchQueue(label: "se.zeekens.Vox.ipc")

    static func socketFile(_ server: Bool) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw VoxError("Set VOX_RUNTIME_DIR to a shorter private path.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw VoxError("Could not create the local socket.") }
        let ok = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                server ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        if ok < 0 {
            close(fd)
            return -1
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    private static func prepare(_ fd: Int32, timeout: Int) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 && uid == geteuid() else { return false }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Darwin inherits O_NONBLOCK from the listening descriptor. Reads on
        // each separate worker queue must wait for the client's first byte.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var t = timeval(tv_sec: timeout, tv_usec: 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout.size(ofValue: t)))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout.size(ofValue: t)))
        return true
    }
    private static func send(_ json: JSON, to fd: Int32) throws {
        let body = try JSONSerialization.data(withJSONObject: json) + Data([10])
        try body.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard n > 0 else { throw VoxError("Unable to send the Vox command.") }
                offset += n
            }
        }
    }
    private static func receive(_ fd: Int32) throws -> JSON {
        var data = Data()
        var block = [UInt8](repeating: 0, count: 8192)
        while data.count < 4_194_304 {
            let n = Darwin.read(fd, &block, block.count)
            guard n > 0 else { break }
            data.append(contentsOf: block.prefix(n))
            if data.last == 10, let obj = try JSONSerialization.jsonObject(with: data) as? JSON { return obj }
        }
        throw VoxError("Vox did not reply in time.")
    }
    static func request(_ body: JSON, timeout: Int = 5) throws -> JSON? {
        let fd = try socketFile(false)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard prepare(fd, timeout: timeout) else { throw VoxError("Unknown Vox socket owner.") }
        try send(body, to: fd)
        return try receive(fd)
    }
    func start(_ handler: @escaping @MainActor (JSON) async throws -> JSON) throws {
        try Store.prepare(Store.main.runtime)
        lock = open(Self.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw VoxError("Vox is already running.") }
        unlink(Self.path)
        let fd = try Self.socketFile(true)
        guard fd >= 0, listen(fd, 12) == 0 else { throw VoxError("Unable to listen for Vox commands.") }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let channel = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        channel.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            DispatchQueue.global().async {
                guard Self.prepare(peer, timeout: 3), let req = try? Self.receive(peer) else {
                    close(peer)
                    return
                }
                Task {
                    defer { close(peer) }
                    do { try Self.send(try await handler(req), to: peer) } catch {
                        try? Self.send(["ok": false, "error": error.localizedDescription], to: peer)
                    }
                }
            }
        }
        channel.setCancelHandler { close(fd) }
        channel.resume()
        listener = channel
    }
    deinit {
        if listener != nil {
            listener?.cancel()
            unlink(Self.path)
        }
        if lock >= 0 { close(lock) }
    }
    static func generate(_ c: Config, text: String?, file: URL?, duration: Double) async throws -> Output? {
        let body: JSON = [
            "command": "agy", "config": try JSONEncoder().encode(c).base64EncodedString(), "text": text ?? "",
            "file": file?.path ?? "", "duration": duration,
        ]
        guard let reply = try await Task.detached(operation: { try request(body, timeout: 150) }).value else {
            return nil
        }
        guard let data = Data(base64Encoded: reply.string("output")), !data.isEmpty else {
            throw VoxError(reply.string("error"))
        }
        return try JSONDecoder().decode(Output.self, from: data)
    }
}
