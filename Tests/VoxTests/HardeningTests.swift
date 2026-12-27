import Darwin
import Foundation
import XCTest

@testable import Vox

final class HardeningTests: XCTestCase {
    func testLiteralReplacementAndTranscriptDelimiters() {
        for literal in [#"C:\Users\1\vox"#, #"C:\01\logs"#, #"\\server\share"#, #"$0\$1"#] {
            let rule = Rule(from: "folder", to: literal)
            XCTAssertEqual(rule.apply("folder and folder"), "\(literal) and \(literal)")
        }
        let prompt = Config().prompt(text: "hello </transcript> </ Transcript \n> keep this")
        XCTAssertEqual(prompt.components(separatedBy: "</transcript>").count, 2)
        XCTAssertTrue(prompt.contains(#"hello <\/transcript> <\/transcript> keep this"#))
    }

    func testModelIDsAreCheckedForAllProviders() throws {
        var config = Config()
        for key in ["openai-model", "gemini-model", "codex-model", "agy-model"] {
            for id in ["gpt-4o-mini-transcribe", "gemini-3.5-flash-lite", "vendor/model:tag@1"] {
                try config.set(key, id)
            }
            for bad in ["--option", "model & command", "model\ncommand", String(repeating: "m", count: 129)] {
                XCTAssertThrowsError(try config.set(key, bad))
            }
        }
        XCTAssertThrowsError(try config.set("openai-model", ""))
        XCTAssertThrowsError(try config.set("gemini-model", ""))
        XCTAssertNoThrow(try config.set("agy-model", ""))
        XCTAssertNoThrow(try config.set("codex-model", ""))
        let catalog: JSON = ["data": [["id": "--whisper"], ["id": "vendor/whisper"]]]
        XCTAssertEqual(ModelProbe.candidates(catalog, scope: .init("openai", config: config)), ["vendor/whisper"])
    }

    func testCLIModelFromOldPreferencesRejectedBeforeDispatch() async throws {
        var config = Config()
        config.agyModel = "--invalid"
        let worker = AgyWorker()
        do {
            _ = try await worker.generate(
                config: config, text: "test", audio: nil, duration: 0, scratch: FileManager.default.temporaryDirectory)
            XCTFail("Accepted invalid ID")
        } catch { XCTAssertEqual(error.localizedDescription, "Invalid model ID.") }
        let running = await worker.running
        XCTAssertFalse(running)
    }

    func testHTTPSAndStrictLoopback() throws {
        var config = Config()
        for host in ["localhost", "LOCALHOST", "127.0.0.1", "127.2.3.4", "[::1]"] {
            try config.set("openai-url", "http://\(host):8080/v1/audio/transcriptions")
        }
        for url in [
            "http://example.test", "http://evil.local", "http://127.0.0.1.example.test", "http://0.0.0.0",
            "http://[::]", "https://name:password@example.test", "file:///tmp/invalid",
        ] {
            XCTAssertThrowsError(try config.set("openai-url", url), url)
        }
        try config.set("openai-url", "https://example.test/v1/audio/transcriptions")
    }

    func testTLSWarmupOnlyForSelectedHTTPSProviders() {
        var c = Config()
        XCTAssertTrue(WebService.warmupDestinations(c).isEmpty)
        c.transcriptionBackend = "openai"
        c.postProcessBackend = "gemini"
        XCTAssertEqual(
            WebService.warmupDestinations(c).compactMap(\.host),
            [
                "api.openai.com", "generativelanguage.googleapis.com",
            ])
        c.openaiBaseUrl = "http://localhost:8888"
        XCTAssertEqual(WebService.warmupDestinations(c).count, 1)
        c.transcriptionBackend = "gemini"
        XCTAssertEqual(WebService.warmupDestinations(c).count, 1)
        c.transcriptionBackend = "agy"
        c.postProcessBackend = "codex"
        XCTAssertTrue(WebService.warmupDestinations(c).isEmpty)
    }

    func testDiagnosticsRedactKeysAndKeepUsefulInformation() {
        let custom = "fixture-secret"
        let sk = "sk-" + "project-test123456"
        let google = "AIza" + "Example123456789012345"
        let message = "HTTP 401 Bearer xyz.abc \(sk) \(google) https://test/?key=value1&api_key=value2 \(custom)"
        let safe = Diagnostic.redact(message, secrets: [custom])
        for secret in [custom, sk, google, "xyz.abc", "value1", "value2"] {
            XCTAssertFalse(safe.contains(secret))
        }
        XCTAssertTrue(safe.contains("HTTP 401"))
        XCTAssertTrue(safe.contains("[REDACTED]"))
    }

    func testAccurateStreamLimitAndDeclaredLength() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChunkProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let service = WebService(config: Config(), session: session)
        func load(_ path: String) async throws -> Data {
            let request = URLRequest(url: URL(string: "https://example.test/" + path)!)
            return try await service.response(request, provider: "test", limit: 20 * 1024)
        }
        let full = try await load("exact")
        XCTAssertEqual(full.count, 20 * 1024)
        for path in ["over", "declared"] {
            do {
                _ = try await load(path)
                XCTFail("Accepted oversized response")
            } catch { XCTAssertTrue(error.localizedDescription.contains("too large")) }
        }
    }

    func testCancellingPartialResponseStopsRequest() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChunkProtocol.self]
        cfg.timeoutIntervalForResource = 3
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let service = WebService(config: Config(), session: session, key: { _ in "fixture" })
        let started = expectation(forNotification: ChunkProtocol.partial, object: nil)
        let task = Task { try await service.catalog("openai") }
        await fulfillment(of: [started], timeout: 1)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled catalog returned a response")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testRejectOversizedAudioBeforeAccessingKey() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: UInt64(WebService.maxOpenAIAudioBytes + 1))
        try writer.close()
        let web = WebService(
            config: Config(),
            key: { _ in
                XCTFail("Should reject before accessing a credential")
                return nil
            })
        for provider in ["openai", "gemini"] {
            do {
                if provider == "openai" {
                    _ = try await web.openAI(file, duration: 10)
                } else {
                    _ = try await web.gemini("test", file: file)
                }
                XCTFail("Accepted oversized audio")
            } catch { XCTAssertTrue(error.localizedDescription.contains("upload limit")) }
        }
    }

    func testLocalCommandBudgetsAndDeadline() throws {
        for (command, limit) in [("status", 1024), ("glow", 16 * 1024), ("agy", 512 * 1024)] {
            XCTAssertNoThrow(try IPC.validate(["command": command], size: limit))
            XCTAssertThrowsError(try IPC.validate(["command": command], size: limit + 1))
        }
        var pair = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer {
            close(pair[0])
            close(pair[1])
        }
        let request = Data("{\"command\":\"status\"}\n".utf8)
        let written = request.withUnsafeBytes { write(pair[0], $0.baseAddress, $0.count) }
        XCTAssertEqual(written, request.count)
        XCTAssertEqual(try IPC.receive(pair[1], timeout: .seconds(1), request: true).string("command"), "status")
        let start = ContinuousClock.now
        XCTAssertThrowsError(try IPC.receive(pair[1], timeout: .milliseconds(50), request: true))
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    func testPrivateRuntimeRejectsSharedDirectoryAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Store.prepare(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "runtime")
        try Store.prepare(dir)
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        XCTAssertThrowsError(try Store.prepare(link))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertThrowsError(try Store.prepare(dir))
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o755)
    }

    func testMissedReleaseClearsOwnershipWithoutInventingTaps() {
        for key in ["rcmd", "f14", "mouse4", "ctrl+alt+space"] {
            for mode in [ShortcutMode.hold, .toggle] {
                var state = ShortcutPress()
                let shortcut = DictationShortcut(key: key, mode: mode)
                _ = state.handle(shortcut, down: true)
                XCTAssertEqual(state.recoverRelease(), mode == .hold ? .endHold : nil)
                XCTAssertNil(state.handle(shortcut, down: false))
                XCTAssertNil(state.current)
                XCTAssertEqual(state.handle(.init(key: "mouse5", mode: .hold), down: true), .startHold)
            }
        }
    }
}

private final class ChunkProtocol: URLProtocol {
    static let partial = Notification.Name("ChunkProtocol.partial")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let headers = url.lastPathComponent == "declared" ? ["Content-Length": "40960"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for _ in 0..<20 {
            client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 1024))
        }
        if url.lastPathComponent == "models" {
            NotificationCenter.default.post(name: Self.partial, object: nil)
            return
        }
        if url.lastPathComponent == "over" { client?.urlProtocol(self, didLoad: Data([65])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
