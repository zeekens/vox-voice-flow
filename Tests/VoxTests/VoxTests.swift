import AVFoundation
import XCTest

@testable import Vox

final class VoxTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appending(path: "VoxTests-\(UUID().uuidString)")
    var store: Store { Store(root: root) }
    override func setUpWithError() throws { try Store.prepare(root) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func wav(silent: Bool = false, seconds: Int = 1) throws -> URL {
        let url = root.appending(path: "it's a test; $path.wav")
        let writer = try AVAudioFile(forWriting: url, settings: Audio.recordingSettings)
        let count = seconds * 16000
        let buffer = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count {
            buffer.floatChannelData![0][i] = silent || i < 8000 ? 0 : sin(Float(i) * 0.1) * 0.1
        }
        try writer.write(from: buffer)
        writer.close()
        return url
    }
    func testStoreAndPermissions() throws {
        try store.configure {
            $0.language = "sv"
            $0.modes.append(Mode(id: "custom", name: "Test", prompt: "Åäö"))
            $0.vocabularyTerms = []
            $0.activeModeId = "custom"
        }
        let c = try store.config()
        XCTAssertEqual(c.mode.prompt, "Åäö")
        XCTAssertEqual(c.vocabularyTerms, [])
        XCTAssertEqual(c.modes.count, 8)
        let data = try Data(contentsOf: root.appending(path: "config.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("ApiKey"))
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appending(path: "config.json").path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertThrowsError(
            try store.configure {
                $0.language = "en"
                try $0.set("mode", "missing")
            })
        XCTAssertEqual(try store.config(), c)
    }
    func testConcurrentLedger() async throws {
        let s = store
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<32 {
                group.addTask {
                    try s.record { data in
                        var entry = Entry(
                            modeId: "clean", modeName: "Clean", language: "sv", transcriptionBackend: "gemini",
                            postProcessBackend: "none")
                        entry.finalText = "\(i)"
                        entry.usages = [
                            Usage(backend: "gemini", model: "m", inputTokens: 3, outputTokens: 4, totalTokens: 7)
                        ]
                        data.append(entry)
                    }
                }
            }
            try await group.waitForAll()
        }
        let ledger = try s.ledger()
        XCTAssertEqual(Set(ledger.history.map(\.finalText)).count, 32)
        XCTAssertEqual(ledger.total.totalTokens, 32 * 7)
        XCTAssertEqual(ledger.total.requests, 32)
    }
    func testHistoryLimitAndIndependentReset() {
        var ledger = Ledger()
        for i in 0...501 {
            var e = Entry(
                modeId: "a", modeName: "a", language: "en", transcriptionBackend: "apple", postProcessBackend: "none")
            e.rawText = String(i)
            e.usages = [Usage(backend: "apple", model: "EN", audioSeconds: 1.5)]
            ledger.append(e)
        }
        XCTAssertEqual(ledger.history.count, 500)
        XCTAssertEqual(ledger.history.first?.rawText, "501")
        XCTAssertEqual(ledger.total.audioSeconds, 753)
        ledger.usage = []
        XCTAssertEqual(ledger.history.count, 500)
        XCTAssertEqual(ledger.total.requests, 0)
    }
    func testShortcuts() throws {
        XCTAssertNil(Shortcut("cmd"))
        XCTAssertNil(Shortcut("g"))
        XCTAssertNil(Shortcut("cmd+cmd+k"))
        XCTAssertEqual(Shortcut("Win+Option+V")?.name, "alt+cmd+v")
        XCTAssertEqual(Shortcut("F17")?.code, 64)
        XCTAssertEqual(Shortcut("ctrl+alt+space")?.code, 49)
    }
    func testOptions() throws {
        let cli = try CLI([
            "process", "--backend", "none", "--mode", "verbatim", "--language", "sv", "--no-paste", "--json", "-",
        ])
        XCTAssertTrue(cli.json)
        XCTAssertEqual(cli.args, ["-"])
        let c = try CLI.overrides(cli.options, config: Config())
        XCTAssertEqual(c.language, "sv")
        XCTAssertEqual(c.mode.id, "verbatim")
        XCTAssertThrowsError(try CLI(["process", "--unknown"]))
        XCTAssertThrowsError(try CLI(["stop", "--mode"]))
        XCTAssertThrowsError(try CLI.overrides(["backend": "bad"], config: c))
    }
    func testSettingsBounds() throws {
        var c = Config()
        try c.set("glow-intensity", "62%")
        try c.set("glow-inset", "-100")
        try c.set("glow-fade", "3000")
        XCTAssertEqual(c.glowIntensity, 0.62)
        XCTAssertEqual(c.glowInset, 0)
        XCTAssertEqual(c.glowFadeMs, 2500)
        XCTAssertThrowsError(try c.set("glow-orbit", "NaN"))
        XCTAssertThrowsError(try c.set("language", "invalid"))
        XCTAssertThrowsError(try c.set("auto-paste", "maybe"))
    }
    func testMenuBarIconDefaultsOnAndCanBeDisabled() throws {
        let legacy = try store.configure { $0.language = "sv" }
        XCTAssertNil(legacy.menuBarIcon)
        XCTAssertTrue(try store.config().showsMenuBarIcon)

        try store.configure { try $0.set("menu-bar-icon", "off") }
        let disabled = try store.config()
        XCTAssertFalse(disabled.showsMenuBarIcon)
        XCTAssertEqual(disabled.language, "sv")

        try store.configure { $0.showsMenuBarIcon = true }
        XCTAssertTrue(try store.config().showsMenuBarIcon)
    }
    func testEmptyKeyInputCannotClearKeychain() throws {
        XCTAssertThrowsError(try CLI.keyValue("-") { nil })
        XCTAssertThrowsError(try CLI.keyValue("-") { "" })
        XCTAssertThrowsError(try CLI.keyValue("-") { " \t " })
        XCTAssertThrowsError(try CLI.keyValue(""))
        XCTAssertEqual(try CLI.keyValue("-") { " example " }, "example")
        XCTAssertEqual(try CLI.keyValue("-") { "--remove" }, "--remove")
        XCTAssertEqual(try CLI(["set", "openai-key", "--remove"]).args, ["openai-key", "--remove"])
        XCTAssertEqual(try CLI.keyValue("--remove"), "")
    }
    func testPrompts() {
        var c = Config()
        c.transcriptionBackend = "gemini"
        c.activeModeId = "translate-sv"
        XCTAssertTrue(c.prompt().contains("Swenglish"))
        XCTAssertTrue(c.prompt().contains("å, ä and ö"))
        XCTAssertTrue(c.prompt().contains(c.mode.prompt))
        XCTAssertTrue(c.prompt().contains("Superwhisper"))
        c.postProcessBackend = "codex"
        XCTAssertFalse(c.prompt().contains(c.mode.prompt))
        XCTAssertTrue(c.prompt().contains("word for word"))
        XCTAssertTrue(c.prompt(text: "input").contains(c.mode.prompt))
        XCTAssertTrue(c.prompt(text: "hej").contains("<transcript>\nhej\n</transcript>"))
    }
    func testReplacements() {
        let rule = Rule(from: "ål", to: "$1")
        XCTAssertEqual(rule.apply("Ål ål ålar kål"), "$1 $1 ålar kål")
        XCTAssertEqual(Rule(from: "C++", to: "C#", caseSensitive: true).apply("C++ c++ XC++"), "C# c++ XC++")
        XCTAssertEqual(Rule(from: "[x]", to: "").apply("[x]abc"), "abc")
    }
    func testCleanAndEcho() throws {
        let fence = String(repeating: "\u{60}", count: 3)
        XCTAssertEqual(try Pipeline.clean(fence + "text\n\"Hej!\"\n" + fence), "Hej!")
        XCTAssertThrowsError(try Pipeline.clean(" [No Speech] "))
        XCTAssertThrowsError(try Pipeline.clean("  "))
        XCTAssertTrue(WebService.echo("Omarchy, Superwhisper, Codex!", hints: Config().hints))
        XCTAssertFalse(WebService.echo("Open Codex", hints: Config().hints))
    }
    func testSilenceAndEmpty() async throws {
        var c = Config()
        c.transcriptionBackend = "custom"
        c.customSttCommand = "exit 1"
        let file = try wav(silent: true)
        do {
            _ = try await Pipeline(store: store).run(.audio(file), config: c)
            XCTFail("Accepted silent audio")
        } catch { XCTAssertEqual(error.localizedDescription, VoxError.silent.localizedDescription) }
        try Data().write(to: file)
        XCTAssertThrowsError(try Audio.inspect(file))
        XCTAssertTrue(try store.ledger().history.isEmpty)
    }
    func testNativeCompressionAndRMS() throws {
        let short = try wav(seconds: 4)
        for backend in ["gemini", "openai"] {
            XCTAssertEqual(try Audio.compact(short, in: root, provider: backend), short)
        }
        let file = try wav(seconds: 8)
        XCTAssertEqual(try Audio.inspect(file), 8, accuracy: 0.01)
        for backend in ["gemini", "openai"] {
            let compressed = try Audio.compact(file, in: root, provider: backend)
            XCTAssertNotEqual(compressed, file)
            XCTAssertEqual(try Audio.inspect(compressed), 8, accuracy: 0.05)
            XCTAssertLessThan(try Data(contentsOf: compressed).count, try Data(contentsOf: file).count)
        }
    }
    func testCustomCommandAndQuotedFilePath() async throws {
        var c = Config()
        c.transcriptionBackend = "custom"
        c.customSttCommand = #"test -f "{audio}" && printf '%s' '{"text":"Hej super whisper"}'"#
        let e = try await Pipeline(store: store).run(.audio(wav()), config: c)
        XCTAssertEqual(e.rawText, "Hej super whisper")
        XCTAssertEqual(e.finalText, "Hej Superwhisper")
        XCTAssertEqual(e.durationMs, 1000)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.runtime.path).count, 0)
    }
    func testTextOnly() async throws {
        let result = try await Pipeline(store: store).run(.text("Check anti-gravity"), config: Config())
        XCTAssertEqual(result.transcriptionBackend, "text")
        XCTAssertEqual(result.finalText, "Check Antigravity")
        XCTAssertEqual(result.rawText, "Check anti-gravity")
    }
    func testCommandTimeoutAndCancellation() async throws {
        do {
            _ = try await Commands.run("/bin/sleep", ["8"], in: root, timeout: 0.05)
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
        let job = Task { try await Commands.run("/bin/sleep", ["8"], in: root) }
        try await Task.sleep(for: .milliseconds(50))
        job.cancel()
        do {
            _ = try await job.value
            XCTFail()
        } catch { XCTAssertTrue(error is CancellationError) }
    }
    func testCodexJSONLines() {
        let result = Commands.parseCodex(
            """
            {"item":{"type":"agent_message","text":"Done"}}
            {"model":"test","usage":{"input_tokens":23,"cached_input_tokens":23,"output_tokens":5}}
            {"usage":{"prompt_tokens":7,"completion_tokens":2}}
            """, errorLog: "", model: "")
        XCTAssertEqual(result.text, "Done")
        XCTAssertEqual(result.usage.model, "test")
        XCTAssertEqual(result.usage.textInputTokens, 7)
        XCTAssertEqual(result.usage.totalTokens, 37)
        XCTAssertEqual(result.usage.requests, 1)
        XCTAssertEqual(Commands.parseCodex("", errorLog: "tokens used\n1,445", model: "").usage.totalTokens, 1445)
    }
    func testEndpoints() throws {
        XCTAssertEqual(
            try WebService.endpoint("https://example.test/v1/audio/transcriptions?x=y", models: true).absoluteString,
            "https://example.test/v1/models")
        XCTAssertThrowsError(try WebService.endpoint("http://example.test/audio"))
        XCTAssertThrowsError(try WebService.endpoint("file:///tmp/file"))
        XCTAssertNoThrow(try WebService.endpoint("http://127.0.0.1:8080/v1/audio/transcriptions"))
    }
    func testOpenAIRequest() async throws {
        let file = try wav()
        var c = Config()
        c.language = "sv"
        let service = WebService(config: c, session: Mock.session, key: { _ in "test" })
        let out = try await service.openAI(file, duration: 1)
        XCTAssertEqual(out.text, "Åäö")
        XCTAssertEqual(out.usage.totalTokens, 32)
        XCTAssertEqual(out.usage.audioInputTokens, 10)
        XCTAssertEqual(out.usage.textInputTokens, 12)
        XCTAssertEqual(out.usage.billing, Billing(path: .meteredAPI, provider: "openai"))
        c.openaiModel = "gpt-4o-transcribe-diarize"
        _ = try await WebService(config: c, session: Mock.session, key: { _ in "test" }).openAI(file, duration: 1)
    }
    func testGeminiBodyPreservesPromptAndBytes() throws {
        let file = root.appending(path: "sample.flac")
        let bytes = Data((0..<131073).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: file)
        let prompt = "Ändra \"å\" / newline\n🤖"
        for input in [nil, file] {
            let data = try WebService.geminiBody(prompt, file: input)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            let parts = try XCTUnwrap(object.objects("contents").first?.objects("parts"))
            XCTAssertEqual(parts.count, input == nil ? 1 : 2)
            XCTAssertEqual(parts[0].string("text"), prompt)
            XCTAssertNil(parts[0]["inlineData"])
            if input != nil {
                let audio = parts[1].object("inlineData")
                XCTAssertEqual(audio.string("mimeType"), "audio/flac")
                XCTAssertEqual(Data(base64Encoded: audio.string("data")), bytes)
                XCTAssertNil(parts[1]["text"])
            }
        }
    }

    func testGeminiCombinedAndText() async throws {
        let service = WebService(config: Config(), session: Mock.session, key: { _ in "test" })
        let audio = try await service.gemini("audio", file: wav(), duration: 4)
        XCTAssertEqual(audio.text, "clean")
        XCTAssertEqual(audio.usage.audioInputTokens, 4)
        XCTAssertEqual(audio.usage.outputTokens, 5)
        XCTAssertEqual(audio.usage.totalTokens, 13)
        XCTAssertEqual(audio.usage.billing, Billing(path: .meteredAPI, provider: "gemini"))
        let text = try await service.gemini("text")
        XCTAssertEqual(text.text, "clean")
        XCTAssertEqual(text.usage.audioSeconds, 0)
        XCTAssertEqual(text.usage.billing, Billing(path: .meteredAPI, provider: "gemini"))
    }
    func testIncompleteGeminiResponseIsRejected() async throws {
        let service = WebService(config: Config(), session: Mock.session, key: { _ in "test" })
        for reason in ["MAX_TOKENS", "SAFETY", "MISSING"] {
            do {
                _ = try await service.gemini(reason)
                XCTFail("Accepted partial text for \(reason)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason == "MAX_TOKENS" ? "output limit" : "complete"))
            }
        }
    }
}

final class Mock: URLProtocol {
    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Mock.self]
        return URLSession(configuration: c)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response: String
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = stream.read(&chunk, maxLength: chunk.count)
                guard count > 0 else { break }
                data.append(contentsOf: chunk.prefix(count))
            }
        }
        if request.url!.host == "api.openai.com" {
            let body = String(decoding: data, as: UTF8.self)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
            XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nsv"))
            XCTAssertTrue(body.contains("audio/wav"))
            XCTAssertEqual(body.contains("name=\"prompt\""), !body.contains("diarize"))
            response =
                #"{"text":"Åäö","usage":{"input_tokens":22,"output_tokens":10,"input_token_details":{"audio_tokens":10,"text_tokens":12}}}"#
        } else {
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test")
            let json = try? JSONSerialization.jsonObject(with: data) as? JSON
            let parts = json?.objects("contents").first?.objects("parts")
            XCTAssertNotNil(parts)
            XCTAssertEqual(parts?.count, parts?.first?.string("text") == "audio" ? 2 : 1)
            let prompt = parts?.first?.string("text") ?? ""
            let reason = ["MAX_TOKENS", "SAFETY"].contains(prompt) ? prompt : "STOP"
            let finish = prompt == "MISSING" ? "" : "\"finishReason\":\"\(reason)\","
            response =
                #"{"candidates":[{\#(finish)"content":{"parts":[{"thought":true,"text":"hidden"},{"text":"clean"}]}}],"usageMetadata":{"promptTokenCount":8,"candidatesTokenCount":3,"thoughtsTokenCount":2,"promptTokensDetails":[{"modality":"AUDIO","tokenCount":4}]}}"#
        }
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
