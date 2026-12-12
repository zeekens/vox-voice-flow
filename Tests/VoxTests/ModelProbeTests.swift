import Foundation
import XCTest

@testable import Vox

final class ModelProbeTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var store: Store { Store(root: root) }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testProviderNamesAndMissingKey() async throws {
        XCTAssertEqual(Config.labels["openai"], "OpenAI API")
        XCTAssertEqual(Config.labels["gemini"], "Gemini API")
        let service = WebService(config: Config(), key: { _ in nil })
        do {
            _ = try await service.catalog("openai")
            XCTFail("No key supplied")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("OpenAI API"))
            XCTAssertFalse(error.localizedDescription.contains("API API"))
        }
    }

    func testOpenAITranscriptionsOnlyAndNoFallback() {
        let scope = ModelProbe.Scope("openai", config: Config())
        func ids(_ names: [String]) -> [String] {
            ModelProbe.candidates(["data": names.map { ["id": $0] }], scope: scope, current: "gpt-audio")
        }
        let wrong = [
            "gpt-4o", "gpt-4o-realtime", "gpt-audio", "whisper-live", "tts-1", "gpt-live-transcribe",
            "gpt-realtime-whisper", "text-embedding-3-small", "assistant", "fasttext",
            "company/whisper_live", "whisper:realtime", "whisper.TTS", "vendor/audio_whisper",
            "streaming/stt", "company.asr_image", "embedding:transcribe",
        ]
        XCTAssertEqual(ids(wrong), [])
        let supported = [
            "gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1", "gpt-4o-transcribe-diarize",
        ]
        XCTAssertEqual(ids(wrong + supported + ["whisper-1", "gpt-4o-mini-transcribe-2025-12-15"]), supported)
        XCTAssertEqual(ids(["company/whisper-large-v3", "asr"]), ["company/whisper-large-v3", "asr"])
    }

    func testGeminiFiltersWrongMethodsModalitiesAndAliases() {
        let invalid = [
            "2.5-flash-preview-tts", "2.5-flash-image", "nano-banana-3", "omni-flash-preview", "4-argon",
            "4-live", "3.5-transcribe-live", "2.5-flash-native-audio-latest", "robotics-er-2-preview",
            "2.5-computer-use-preview", "3.1-pro-preview-customtools", "embedding-001", "4-flash/other", "2.5-pro",
        ]
        let valid = [
            "3.5-transcribe", "3.5-flash-lite", "3.1-flash-lite", "3.8-flash", "3.7-flash", "4-hydrogen", "4-neon",
        ]
        let extra = [
            "3.5-flash", "3.1-flash-lite-preview", "3.8-flash-001", "flash-latest", "4-carbon",
            "3.8-flash-preview-05-20",
        ]
        var google: [JSON] = (invalid + valid + extra + valid).map {
            ["name": "models/gemini-" + $0, "supportedGenerationMethods": ["generateContent"]]
        }
        google.append(contentsOf: [
            ["name": "models/gemini-8-flash", "supportedGenerationMethods": ["embedContent"]],
            [
                "name": "models/gemini-7-flash", "supportedGenerationMethods": ["generateContent"],
                "inputModalities": ["TEXT"],
            ],
            [
                "name": "models/gemini-6-flash", "supportedGenerationMethods": ["generateContent"],
                "outputModalities": ["AUDIO"],
            ],
            ["name": "models/gemini-5-flash"],
        ])
        var config = Config()
        config.transcriptionBackend = "gemini"
        func names() -> [String] {
            ModelProbe.candidates(["models": google], scope: .init("gemini", config: config), current: "gemini-4-live")
        }
        XCTAssertEqual(names(), valid.map { "gemini-" + $0 })
        config.postProcessBackend = "gemini"
        XCTAssertFalse(names().contains("gemini-3.5-transcribe"))
        XCTAssertFalse(names().contains("gemini-7-flash"))
        config.transcriptionBackend = "apple"
        XCTAssertTrue(names().contains("gemini-7-flash"))
        XCTAssertFalse(names().contains("gemini-3.5-transcribe"))
    }

    func testStableModelsAndDistinctVersionsTakePriorityOverPreviewAliases() {
        let stable = "gemini-2.5-flash"
        let preview = "gemini-3-flash-preview"
        let snapshot = preview + "-06-03"
        func names(_ models: [String], saved: String = "") -> [String] {
            let catalog: [JSON] = models.map {
                ["name": "models/" + $0, "supportedGenerationMethods": ["generateContent"]]
            }
            return ModelProbe.candidates(["models": catalog], scope: .init("gemini", config: Config()), current: saved)
        }
        XCTAssertEqual(names([snapshot, preview, stable]), [stable, preview])
        XCTAssertEqual(names([snapshot, preview, stable, "gemini-3-flash"]), ["gemini-3-flash", stable])
        XCTAssertEqual(names([stable, preview, snapshot, "gemini-3-flash"], saved: snapshot), [snapshot, stable])
        XCTAssertEqual(names([snapshot, preview]), [preview])
    }

    func testProModelsNeverCountTowardsTestRequests() {
        let names = [
            "gemini-pro-latest", "gemini-2.5-pro", "gemini-3.1-Pro-preview", "gemini-4-pro-transcribe",
            "gemini-4-flash-pro", "gemini-3.5-flash-production",
        ]
        var catalog: [JSON] = names.map { ["name": "models/" + $0, "supportedGenerationMethods": ["generateContent"]] }
        catalog.append([
            "name": "models/gemini-5-flash", "baseModelId": "gemini-5-pro",
            "supportedGenerationMethods": ["generateContent"],
        ])
        for (speech, post, limit) in [("gemini", "none", 1), ("gemini", "gemini", 2), ("apple", "gemini", 1)] {
            var config = Config()
            config.transcriptionBackend = speech
            config.postProcessBackend = post
            let scope = ModelProbe.Scope("gemini", config: config)
            let ids = ModelProbe.candidates(["models": catalog], scope: scope, current: "gemini-4-flash-pro")
            XCTAssertEqual(ids, ["gemini-3.5-flash-production"])
            XCTAssertEqual(ModelProbe(scope: scope, credential: .init("test-key"), candidates: ids).requestLimit, limit)
        }
        let proxy = ["data": [["id": "whisper-pro"], ["id": "company/stt_pro"], ["id": "gpt-pro-transcribe"]]]
        XCTAssertTrue(ModelProbe.candidates(proxy, scope: .init("openai", config: Config())).isEmpty)
    }

    private func service(audio: Bool = true, text: Bool = false) -> WebService {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ProbeHTTP.self]
        var c = Config()
        c.transcriptionBackend = audio ? "gemini" : "apple"
        c.postProcessBackend = text ? "gemini" : "none"
        c.openaiBaseUrl = "https://proxy.example.test/v1/audio/transcriptions"
        c.vocabularyTerms = ["private-sample"]
        c.replacements = [.init(from: "private-sample", to: "other")]
        c.modes[0].prompt = "private-sample"
        return WebService(config: c, session: URLSession(configuration: cfg), key: { _ in "test-key" })
    }

    func testPagerAndAudioValidationRejectNonTranscripts() async throws {
        let web = service()
        let plan = try await ModelProbe.discover("gemini", using: web)
        XCTAssertEqual(
            plan.candidates,
            ["gemini-3.5-transcribe", "gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-3.7-flash", "gemini-4-neon"])
        let report = try await plan.verify(using: web, store: store)
        XCTAssertEqual(report.models, ["gemini-3.5-transcribe", "gemini-3.8-flash"])
        XCTAssertEqual(report.unavailable, 1)
        XCTAssertEqual(report.tested, 5)
        XCTAssertEqual(try store.ledger().history.count, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.runtime.path).isEmpty)
    }

    func testSharedGeminiModelMustPassBothRequests() async throws {
        let web = service(text: true)
        let plan = try await ModelProbe.discover("gemini", using: web)
        XCTAssertEqual(plan.requestLimit, plan.candidates.count * 2)
        let report = try await plan.verify(using: web, store: store)
        XCTAssertTrue(report.models.isEmpty)
        let textOnly = service(audio: false, text: true)
        let textPlan = try await ModelProbe.discover("gemini", using: textOnly)
        let textReport = try await textPlan.verify(using: textOnly, store: store)
        XCTAssertEqual(textReport.models, ["gemini-3.7-flash"])
    }

    func testOpenAIProxyVerificationAndEndpointChange() async throws {
        let web = service()
        let plan = try await ModelProbe.discover("openai", using: web)
        var changed = web
        changed.config.openaiBaseUrl = "https://other.example.test/v1/audio/transcriptions"
        do {
            _ = try await plan.verify(using: changed, store: store)
            XCTFail("A different endpoint must invalidate approval")
        } catch is CancellationError {}
        let report = try await plan.verify(using: web, store: store)
        XCTAssertEqual(report.models, ["whisper-1"])
        XCTAssertEqual(report.tested, 2)
    }

    func testChangedKeyRequiresANewProbeBeforeBillableRequests() async throws {
        var web = service(audio: false, text: true)
        var reads = 0
        web.key = { _ in
            reads += 1
            return reads == 1 ? "test-key" : "another-account"
        }
        let plan = try await ModelProbe.discover("gemini", using: web)
        XCTAssertEqual(reads, 1, "All catalog pages must use the same key")
        XCTAssertFalse(plan.candidates.isEmpty)
        do {
            _ = try await plan.verify(using: web, store: store)
            XCTFail("The changed key must be rejected before sending a test request")
        } catch {
            XCTAssertEqual(error.localizedDescription, ModelProbe.Credential.changedMessage)
        }
        let report = try await plan.verify(using: service(audio: false, text: true), store: store)
        XCTAssertTrue(report.credential.matches("test-key"))
        XCTAssertFalse(report.credential.matches("another-account"))
        XCTAssertFalse(report.credential.matches(nil))
    }

    @MainActor func testReportInvalidation() throws {
        let s = Session(store: store)
        s.config.transcriptionBackend = "gemini"
        s.modelReports["gemini"] = .init(
            scope: .init("gemini", config: s.config), credential: .init("test-key"), models: ["x"], tested: 1,
            unavailable: 0)
        s.config.geminiModel = "x"
        XCTAssertNotNil(s.modelReports["gemini"])
        s.config.postProcessBackend = "gemini"
        XCTAssertNil(s.modelReports["gemini"])
        s.modelReports["openai"] = .init(
            scope: .init("openai", config: s.config), credential: .init("test-key"), models: ["x"], tested: 1,
            unavailable: 0)
        s.apiKeyChanged("openai")
        XCTAssertNil(s.modelReports["openai"])
    }
}

private final class ProbeHTTP: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private func respond(_ json: JSON, _ code: Int = 200) {
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func startLoading() {
        let url = request.url!
        let google = url.host == "generativelanguage.googleapis.com"
        if google {
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        } else {
            XCTAssertEqual(url.host, "proxy.example.test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        }
        if request.httpMethod == "GET" {
            if google {
                XCTAssertEqual(url.path, "/v1beta/models")
                let second = url.query?.contains("pageToken=") == true
                let names =
                    second
                    ? ["4-neon", "3.7-flash", "2.5-pro", "3.5-flash-lite"]
                    : ["3.5-transcribe", "3.8-flash", "3.8-flash-tts"]
                let models: [JSON] = names.map {
                    ["name": "models/gemini-" + $0, "supportedGenerationMethods": ["generateContent"]]
                }
                respond(["models": models, "nextPageToken": second ? "" : "second&batch"])
            } else {
                XCTAssertEqual(url.path, "/v1/models")
                respond(["data": [["id": "whisper-1"], ["id": "gpt-4o-transcribe"], ["id": "gpt-audio"]]])
            }
            return
        }
        XCTAssertEqual(request.httpMethod, "POST")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                guard n > 0 else { break }
                data.append(contentsOf: buffer.prefix(n))
            }
        }
        let body = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(body.contains("private-sample"))
        if !google {
            XCTAssertEqual(url.path, "/v1/audio/transcriptions")
            XCTAssertTrue(body.contains("audio/wav"))
            XCTAssertTrue(body.contains("RIFF"))
            respond(["text": body.contains("whisper-1") ? "Blue River Seven." : ""])
            return
        }
        XCTAssertTrue(url.path.hasSuffix(":generateContent"))
        let payload = try! JSONSerialization.jsonObject(with: data) as! JSON
        let partsIn = payload.objects("contents").first?.objects("parts") ?? []
        let audio = partsIn.count == 2
        if audio {
            let inline = partsIn[1].object("inlineData")
            XCTAssertEqual(inline.string("mimeType"), "audio/wav")
            XCTAssertEqual(Data(base64Encoded: inline.string("data"))?.prefix(4), Data("RIFF".utf8))
            XCTAssertFalse(partsIn[0].string("text").lowercased().contains("blue river"))
        }
        if url.path.contains("neon") {
            respond([:], 429)
            return
        }
        XCTAssertFalse(url.path.contains("-pro"), "Pro must be excluded before sending a test")
        if url.path.contains("flash-lite") {
            respond([:], 404)
            return
        }
        let passes = audio ? !url.path.contains("3.7-flash") : url.path.contains("3.7-flash")
        let parts = [["text": passes ? "Blue river 7." : "I cannot do that."]]
        respond(["candidates": [["finishReason": "STOP", "content": ["parts": parts]]]])
    }
}
