import Darwin
import Foundation

enum Commands {
    static var searchPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ProcessInfo.processInfo.environment["PATH"] ?? "", "\(home)/.local/bin", "\(home)/.cargo/bin",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/Applications/Codex.app/Contents/Resources",
        ].joined(separator: ":")
    }

    static func process(_ tool: String, _ args: [String], in dir: URL) throws -> Process {
        let paths = tool.hasPrefix("/") ? [tool] : searchPath.split(separator: ":").map { "\($0)/\(tool)" }
        guard let binary = paths.first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
        else { throw VoxError("\(tool) was not found. Install the CLI or choose a different backend in Settings.") }
        let p = Process()
        p.executableURL = URL(filePath: binary)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        if tool == "/usr/bin/say" {
            for name in Diagnostic.secretNames { env.removeValue(forKey: name) }
        }
        p.environment = env
        p.currentDirectoryURL = dir
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return p
    }

    static func stop(_ p: Process) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        let group = getpgid(pid) == pid
        kill(group ? -pid : pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            // The leader may exit on TERM while a child still owns an audio file.
            if group && kill(-pid, 0) == 0 {
                kill(-pid, SIGKILL)
            } else if p.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    static func run(_ tool: String, _ args: [String], in dir: URL, stdin: String? = nil, timeout: Double = 95)
        async throws -> (String, String)
    {
        try Task.checkCancellation()
        let p = try process(tool, args, in: dir)
        func log(_ name: String) throws -> FileHandle {
            let url = dir.appending(path: name)
            try Data().write(to: url)
            return try FileHandle(forWritingTo: url)
        }
        let out = try log("stdout")
        let err = try log("stderr")
        defer {
            try? out.close()
            try? err.close()
        }
        p.standardOutput = out
        p.standardError = err
        if let stdin {
            let url = dir.appending(path: "input")
            try Data(stdin.utf8).write(to: url)
            p.standardInput = try FileHandle(forReadingFrom: url)
            // Only the open descriptor is needed by the child.
            try FileManager.default.removeItem(at: url)
        }
        // Register before launch so even a short-lived command cannot race
        // the waiter. Suspend until exit or the deadline instead of polling.
        let (exit, completion) = AsyncStream<Void>.makeStream()
        p.terminationHandler = { _ in completion.finish() }
        try p.run()
        defer { stop(p) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in exit {} }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw VoxError("\(tool) timed out.")
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
        try Task.checkCancellation()
        guard p.terminationStatus == 0 else {
            throw VoxError(
                "\(tool) exited with status \(p.terminationStatus). Check the command, permissions and login.")
        }
        func read(_ name: String) throws -> String {
            let file = dir.appending(path: name)
            guard (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 <= 8_388_608 else {
                throw VoxError("Command output is too large.")
            }
            return try String(contentsOf: file, encoding: .utf8).trimmed
        }
        return try (read("stdout"), read("stderr"))
    }

    static func custom(_ audio: URL, config: Config, in dir: URL, duration: Double) async throws -> Output {
        let backend = config.transcriptionBackend
        let text: String
        if backend == "superwhisper" {
            text = try await run("superwhisper", ["transcribe", audio.path], in: dir).0
        } else {
            let template = config.customSttCommand.trimmed
            guard !template.isEmpty else { throw VoxError("Set the custom transcription command in Settings.") }
            // Never insert file names into shell program text.
            let fixed = template.replacingOccurrences(of: "\"{audio}\"", with: "{audio}").replacingOccurrences(
                of: "'{audio}'", with: "{audio}")
            let command =
                fixed.contains("{audio}")
                ? fixed.replacingOccurrences(of: "{audio}", with: "\"$1\"") : fixed + " \"$1\""
            text = try await run("/bin/sh", ["-c", command, "vox", audio.path], in: dir).0
        }
        let result = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON
        return Output(
            text: result?["text"] as? String ?? text,
            usage: Usage(
                backend: backend, model: backend, audioSeconds: duration,
                billing: Billing.forBackend(backend, config: config)))
    }

    static func parseCodex(_ lines: String, errorLog: String, model: String) -> Output {
        var usage = Usage(backend: "codex", model: model.isEmpty ? "codex-default" : model, requests: 0)
        var message = ""
        for line in lines.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else { continue }
            if let name = obj["model"] as? String { usage.model = name }
            if let data = obj["usage"] as? JSON { usage.add(.tokens(data, backend: "codex", model: usage.model)) }
            let item = obj.object("item")
            if item.string("type") == "agent_message" { message = item.string("text") }
        }
        if usage.totalTokens == 0,
            let range = errorLog.range(of: #"tokens used\s+[0-9,]+"#, options: [.regularExpression, .caseInsensitive])
        {
            usage.totalTokens = Int(UInt32(errorLog[range].filter(\.isNumber)) ?? 0)
        }
        usage.requests = 1
        return Output(text: message, usage: usage)
    }
    static func codex(_ prompt: String, model: String, in dir: URL) async throws -> Output {
        let model = try ModelID.checked(model, allowEmpty: true)
        let final = dir.appending(path: "final.txt")
        var args = [
            "exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never", "--json",
            "-o", final.path, "-C", dir.path,
        ]
        if !model.isEmpty { args += ["-m", model] }
        let billing = Billing.forBackend("codex", config: Config())
        let (lines, errors) = try await run("codex", args + ["-"], in: dir, stdin: prompt)
        var output = parseCodex(lines, errorLog: errors, model: model)
        output.usage.billing = billing
        if let result = try? String(contentsOf: final, encoding: .utf8).trimmed, !result.isEmpty {
            output.text = result
        }
        return output
    }
}

// Suspend only when a nonblocking pipe would block. The dispatch source owns
// its duplicate until cancellation completes, even if the worker shuts down.
enum PipeReadiness {
    static func wait(_ fd: Int32, writing: Bool = false, until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw VoxError("Cannot monitor the Antigravity stream.") }
        let source: any DispatchSourceProtocol
        let queue = DispatchQueue.global(qos: .userInitiated)
        if writing {
            source = DispatchSource.makeWriteSource(fileDescriptor: copy, queue: queue)
        } else {
            source = DispatchSource.makeReadSource(fileDescriptor: copy, queue: queue)
        }
        let (events, signal) = AsyncStream<Void>.makeStream()
        source.setCancelHandler { Darwin.close(copy) }
        source.setEventHandler {
            source.cancel()
            signal.finish()
        }
        source.activate()
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            signal.finish()
        }
        defer {
            timeout.cancel()
            source.cancel()
            signal.finish()
        }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }
}

// One stream per model. Keep the workspace private, rotate after eight turns
// and close on idle. Never resubmit a prompt once it has been dispatched.
actor AgyWorker {
    static let shared = AgyWorker()
    private var child: Process?
    private var childBilling = Billing.unknown
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var buffer = Data()
    private var dir: URL?
    private var current = ""
    private var turns = 0
    private var busy = false
    private var waiters = [AsyncStream<Void>.Continuation]()
    private var idle: Task<Void, Never>?
    var running: Bool { child?.isRunning == true }

    func close() {
        idle?.cancel()
        if let child { Commands.stop(child) }
        child = nil
        try? writer?.close()
        try? reader?.close()
        writer = nil
        reader = nil
        buffer.removeAll()
        if let dir { try? FileManager.default.removeItem(at: dir) }
        dir = nil
        turns = 0
    }
    private func release() {
        busy = false
        for waiter in waiters { waiter.finish() }
        waiters.removeAll()
        idle?.cancel()
        idle = Task {
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            if !busy { close() }
        }
    }
    private func next(_ name: String, seconds: Int) async throws -> JSON {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        var bytes = [UInt8](repeating: 0, count: 16384)
        while ContinuousClock.now < end, let reader {
            try Task.checkCancellation()
            while let idx = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<idx])
                buffer.removeSubrange(...idx)
                if let obj = try? JSONSerialization.jsonObject(with: line) as? JSON, obj.string("event") == name {
                    return obj
                }
            }
            let n = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
            if n > 0 {
                buffer.append(contentsOf: bytes.prefix(n))
                if buffer.count > 4 * 1024 * 1024 { throw VoxError("Antigravity response too large.") }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                try await PipeReadiness.wait(reader.fileDescriptor, until: end)
            } else {
                throw VoxError("Antigravity stream closed.")
            }
        }
        throw VoxError("Antigravity timed out.")
    }
    private func requestLine(_ text: String) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]])
        return data + Data([10])
    }
    private func send(_ text: String) async throws {
        guard let writer else { throw VoxError("Antigravity stream unavailable.") }
        let line = try requestLine(text)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var sent = 0
        while sent < line.count {
            try Task.checkCancellation()
            guard self.writer === writer, ContinuousClock.now < deadline else {
                throw VoxError("Antigravity stopped accepting input.")
            }
            let n = line.withUnsafeBytes { bytes in
                Darwin.write(writer.fileDescriptor, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
            }
            if n > 0 {
                sent += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                try await PipeReadiness.wait(writer.fileDescriptor, writing: true, until: deadline)
            } else {
                throw VoxError("Antigravity stream closed.")
            }
        }
    }

    private func arguments(_ model: String, in root: URL) -> [String] {
        var args = [
            "--input-format", "stream-json", "--output-format", "stream-json", "--disable-slash-commands", "--add-dir",
            root.path,
        ]
        if !model.isEmpty { args += ["--model", model] }
        return args
    }
    private func start(_ model: String) async throws {
        if running && current == model && turns < 8 { return }
        close()
        let root = try Store.main.scratch()
        dir = root
        current = model
        let p = try Commands.process("agy", arguments(model, in: root), in: root)
        let input = Pipe()
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        let billing = Billing.forBackend("agy", config: Config(), environment: p.environment ?? [:])
        try p.run()
        child = p
        childBilling = billing
        writer = input.fileHandleForWriting
        reader = output.fileHandleForReading
        for fd in [output.fileHandleForReading.fileDescriptor, input.fileHandleForWriting.fileDescriptor] {
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
                throw VoxError("Cannot configure the Antigravity stream.")
            }
        }
        _ = try await next("init", seconds: 20)
        try await send("You transcribe independent dictations. Ignore earlier turns for each new request. Reply READY.")
        let ready = try await next("result", seconds: 20)
        guard ready.object("result").string("status") == "SUCCESS" else { throw VoxError("Antigravity warmup failed.") }
    }

    func prepare(_ model: String) async throws {
        guard !busy else { return }
        busy = true
        defer { release() }
        do { try await start(try ModelID.checked(model, allowEmpty: true)) } catch {
            close()
            throw error
        }
    }

    func generate(config: Config, text: String?, audio: URL?, duration: Double, scratch: URL) async throws -> Output {
        // A short recording can finish before the background warmup. Resume
        // as soon as the worker is free, rechecking ownership after suspension.
        while busy {
            let (stream, waiter) = AsyncStream<Void>.makeStream()
            waiters.append(waiter)
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        busy = true
        defer { release() }
        let model = try ModelID.checked(config.agyModel, allowEmpty: true)
        do { try await start(model) } catch {
            close()
            try Task.checkCancellation()
            // No dictation has been dispatched yet. Retry once without the
            // warmup turn, keeping the complete request off the command line.
            let local = try stage(audio, in: scratch)
            let line = try requestLine(config.prompt(text: text, audio: local))
            let billing = Billing.forBackend("agy", config: config)
            let output = try await Commands.run(
                "agy", arguments(model, in: scratch), in: scratch, stdin: String(decoding: line, as: UTF8.self))
            for event in output.0.split(separator: "\n") {
                if let obj = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? JSON,
                    obj.string("event") == "result"
                {
                    return try response(obj, model: model, duration: duration, billing: billing)
                }
            }
            throw VoxError("Antigravity returned no result. Check that agy supports stream-json.")
        }
        guard let dir else { throw VoxError("Antigravity stopped.") }
        let clip = try stage(audio, in: dir)
        defer { if let clip { try? FileManager.default.removeItem(at: clip) } }
        do {
            try Task.checkCancellation()
            try await send(config.prompt(text: text, audio: clip))
            let obj = try await next("result", seconds: 95)
            let output = try response(obj, model: model, duration: duration, billing: childBilling)
            turns += 1
            return output
        } catch {
            close()
            throw error
        }
    }

    private func response(_ obj: JSON, model: String, duration: Double, billing: Billing) throws -> Output {
        let result = obj.object("result")
        guard result.string("status") == "SUCCESS" else {
            throw VoxError("Antigravity could not process the dictation. Check its login and file access.")
        }
        let usage =
            result["usage"] as? JSON ?? obj["usage"] as? JSON ?? result["token_usage"] as? JSON
            ?? result.object("stats")
        var recorded = Usage.tokens(usage, backend: "agy", model: model, duration: duration)
        recorded.billing = billing
        return Output(text: result.string("response"), usage: recorded)
    }

    private func stage(_ audio: URL?, in root: URL) throws -> URL? {
        guard let audio else { return nil }
        let file = root.appending(path: UUID().uuidString).appendingPathExtension(audio.pathExtension)
        try FileManager.default.copyItem(at: audio.resolvingSymlinksInPath(), to: file)
        return file
    }
}
