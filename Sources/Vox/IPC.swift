import Darwin
import Foundation

// A private, per-user Unix socket coordinates the menu bar, CLI and window.
// Each connection carries one newline-terminated request and reply.
final class IPC {
    struct AlreadyRunning: Error {}
    private static let maxReply = 4 * 1024 * 1024
    private static let maxRequest = 512 * 1024
    private let slots = DispatchSemaphore(value: 16)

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
    static func validate(_ json: JSON, size: Int) throws {
        let limit: Int
        switch json.string("command") {
        case "agy": limit = maxRequest
        case "glow": limit = 16 * 1024
        default: limit = 1024
        }
        guard size <= limit else { throw VoxError("Vox command is too large.") }
    }

    private static func send(_ json: JSON, to fd: Int32, request: Bool = false) throws {
        let body = try JSONSerialization.data(withJSONObject: json) + Data([10])
        if request { try validate(json, size: body.count) }
        guard body.count <= maxReply else { throw VoxError("Vox reply is too large.") }
        try body.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard n > 0 else { throw VoxError("Unable to send the Vox command.") }
                offset += n
            }
        }
    }
    static func receive(_ fd: Int32, timeout: Duration, request: Bool = false) throws -> JSON {
        let limit = request ? maxRequest : maxReply
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var data = Data()
        var block = [UInt8](repeating: 0, count: 8192)
        // SO_RCVTIMEO alone resets on each read. Bound the entire message too.
        while data.count < limit {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let ms = remaining.seconds * 1000 + remaining.attoseconds / 1_000_000_000_000_000
            var socket = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard ms > 0, poll(&socket, 1, Int32(clamping: ms)) > 0 else { break }
            let n = recv(fd, &block, min(block.count, limit - data.count), MSG_DONTWAIT)
            guard n > 0 else { break }
            data.append(contentsOf: block.prefix(n))
            if data.last == 10, let obj = try JSONSerialization.jsonObject(with: data) as? JSON {
                if request { try validate(obj, size: data.count) }
                return obj
            }
        }
        throw VoxError(data.count == limit ? "Vox message is too large." : "Vox did not reply in time.")
    }
    static func request(_ body: JSON, timeout: Int = 5) throws -> JSON? {
        let fd = try socketFile(false)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard prepare(fd, timeout: timeout) else { throw VoxError("Unknown Vox socket owner.") }
        try send(body, to: fd, request: true)
        return try receive(fd, timeout: .seconds(timeout))
    }
    func start(_ handler: @escaping @MainActor (JSON) async throws -> JSON) throws {
        try Store.prepare(Store.main.runtime)
        lock = open(Self.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw VoxError("Cannot open the Vox runtime lock.") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw AlreadyRunning() }
            throw VoxError("Cannot lock the Vox runtime directory.")
        }
        unlink(Self.path)
        let fd = try Self.socketFile(true)
        guard fd >= 0 else { throw VoxError("Unable to bind the Vox socket.") }
        guard listen(fd, 12) == 0 else {
            close(fd)
            unlink(Self.path)
            throw VoxError("Unable to listen for Vox commands.")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let channel = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        channel.setEventHandler { [slots] in
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else {
                close(peer)
                return
            }
            DispatchQueue.global().async {
                guard Self.prepare(peer, timeout: 3),
                    let req = try? Self.receive(peer, timeout: .seconds(3), request: true)
                else {
                    close(peer)
                    slots.signal()
                    return
                }
                Task {
                    defer {
                        close(peer)
                        slots.signal()
                    }
                    do { try Self.send(try await handler(req), to: peer) } catch {
                        try? Self.send(["ok": false, "error": Diagnostic.redact(error.localizedDescription)], to: peer)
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
