import Combine
import Darwin
import Foundation
import XCTest

@testable import Vox

final class RuntimeTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var store: Store { Store(root: root) }

    override func setUpWithError() throws { try Store.prepare(root) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func entry(_ id: String, usages: [Usage] = []) -> Entry {
        Entry(
            id: id, modeId: "clean", modeName: "Clean", language: "en", transcriptionBackend: "apple",
            postProcessBackend: "none", rawText: id, finalText: id, usages: usages)
    }

    func testPipeReadinessHandlesInputTimeoutAndCancellation() async throws {
        let pipe = Pipe()
        let input = pipe.fileHandleForReading.fileDescriptor
        let output = pipe.fileHandleForWriting.fileDescriptor
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(20))
        try await PipeReadiness.wait(input, until: deadline)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now, deadline)
        let cancelled = Task { try await PipeReadiness.wait(input, until: .now + .seconds(5)) }
        try await Task.sleep(for: .milliseconds(10))
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("Waiting for a pipe should be cancellable")
        } catch is CancellationError {}
        try await PipeReadiness.wait(output, writing: true, until: .now + .seconds(2))
        let ready = Task { try await PipeReadiness.wait(input, until: .now + .seconds(2)) }
        try pipe.fileHandleForWriting.write(contentsOf: Data([42]))
        try await ready.value
        XCTAssertEqual(try pipe.fileHandleForReading.read(upToCount: 1), Data([42]))
    }

    func testDuplicateTokenBreakdownsCountEachModalityOnce() throws {
        let parts: [JSON] = [["modality": "AUDIO", "tokenCount": 200], ["modality": "TEXT", "tokenCount": 11]]
        var data: JSON = [
            "promptTokensDetails": parts, "prompt_tokens_details": parts, "promptTokenCount": 211,
            "candidatesTokenCount": 5, "thoughtsTokenCount": 2,
        ]
        let provider = "gemini"
        let model = "gemini-2.5-flash"
        let gemini = Usage.tokens(data, backend: provider, model: model)
        XCTAssertEqual(gemini.audioInputTokens, 200)
        XCTAssertEqual(gemini.textInputTokens, 11)
        XCTAssertEqual(gemini.outputTokens, 7)
        XCTAssertEqual(gemini.totalTokens, 218)
        let price = try XCTUnwrap(ModelPricing.lookup(provider, model))
        let expected = try XCTUnwrap(price.estimate(gemini))
        data["audio_tokens"] = 200
        XCTAssertEqual(price.estimate(.tokens(data, backend: provider, model: model)), expected)
        let openAI = Usage.tokens(
            [
                "input_tokens": 211,
                "input_tokens_details": ["audio_tokens": 200, "text_tokens": 11, "cached_tokens": 4],
            ],
            backend: "openai", model: "gpt-4o-transcribe")
        XCTAssertEqual(openAI.audioInputTokens, 200)
        XCTAssertEqual(openAI.textInputTokens, 11)
        XCTAssertEqual(openAI.cachedInputTokens, 4)
    }

    func testInvalidUsageCountersCannotOverflowOrInventACost() {
        let invalid: [Any] = [Int.max, -7, true, 1.5, "10"]
        for counter in invalid {
            let item = Usage.tokens(
                ["input_tokens": counter, "output_tokens": 1, "seconds": Double.infinity],
                backend: "gemini", model: "gemini-2.5-flash", duration: 7)
            XCTAssertEqual(item.audioSeconds, 7)
            XCTAssertEqual(item.totalTokens, 0)
            var cost = UsageCost()
            cost.record(item, billing: Billing(path: .meteredAPI, provider: "gemini"))
            XCTAssertEqual(cost.status, .unpriced)
        }
        let huge = Commands.parseCodex("", errorLog: "tokens used 9,223,372,036,854,775,807", model: "test")
        XCTAssertEqual(huge.usage.totalTokens, 0)
    }

    func testReadOnlyProjectionsMatchFullLedger() throws {
        XCTAssertEqual(try store.history(limit: 0).count, 0)
        XCTAssertEqual(try store.usageReport(.today).cost.status, .empty)
        let usage = Usage(
            backend: "openai", model: "whisper-1", audioSeconds: 30,
            billing: Billing(path: .meteredAPI, provider: "openai"))
        let ledger = try store.record { ledger in
            for i in 0..<12 { ledger.append(entry(String(i), usages: [usage])) }
        }
        let url = root.appending(path: "ledger.json")
        let bytes = try Data(contentsOf: url)
        for limit in [0, 1, 5, Int.max] {
            let page = try store.history(limit: limit)
            XCTAssertEqual(page.count, ledger.history.count)
            XCTAssertEqual(page.items, Array(ledger.history.prefix(limit)))
        }
        for period in UsagePeriod.allCases {
            let report = try store.usageReport(period)
            XCTAssertEqual(report.total.requests, period.report(ledger).total.requests)
            XCTAssertEqual(report.cost.usd, 0.036, accuracy: 1e-8)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testProjectionsCannotRewriteIncompleteData() throws {
        let path = root.appending(path: "ledger.json")
        let good = try CLI.encoded(entry("one"))
        let data = try JSONSerialization.data(withJSONObject: ["history": [good, [:]], "usage": []] as JSON)
        try data.write(to: path)
        XCTAssertEqual(try store.history(limit: 1).items.map(\.id), ["one"])
        XCTAssertEqual(try store.history(limit: 0).count, 2)
        XCTAssertThrowsError(try store.history(limit: 2))
        XCTAssertThrowsError(try store.record { $0.resetUsage() })
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testCachedLedgerHonorsSameLengthReplacementAndFailedWrite() async throws {
        let s = store
        _ = try await s.append(entry("old"))
        let path = root.appending(path: "ledger.json")
        let bytes = try Data(contentsOf: path)
        let replacement = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "old", with: "new")
        try Data(replacement.utf8).write(to: path, options: .atomic)
        _ = try await s.append(entry("added"))
        XCTAssertEqual(try s.ledger().history.map(\.id), ["added", "new"])
        try Data("invalid".utf8).write(to: path, options: .atomic)
        XCTAssertThrowsError(try s.record { $0.history.removeAll() })
        XCTAssertEqual(try Data(contentsOf: path), Data("invalid".utf8))
    }

    func testFullLedgerRepeatedSavesKeepLimitsAndExternalChanges() async throws {
        let s = store
        let sample = Usage(
            backend: "apple", model: "Dictation · en_US", audioSeconds: 8,
            billing: Billing(path: .local), stage: .transcription)
        var ledger = Ledger()
        for i in 0..<500 { ledger.append(entry(String(i), usages: [sample])) }
        var encoded = try XCTUnwrap(try CLI.encoded(ledger) as? JSON)
        encoded["usageEvents"] = Array(repeating: try CLI.encoded(sample), count: 5000)
        var total = sample
        total.requests = 5000
        total.audioSeconds = 40000
        encoded["usage"] = try CLI.encoded([total])
        try JSONSerialization.data(withJSONObject: encoded).write(to: root.appending(path: "ledger.json"))
        _ = try s.ledger()
        var warm = [Duration]()
        var cold = [Duration]()
        for n in 0..<5 {
            var start = ContinuousClock.now
            _ = try await s.append(entry("warm-\(n)", usages: [sample]))
            warm.append(start.duration(to: .now))
            start = .now
            _ = try await store.append(entry("cold-\(n)", usages: [sample]))
            cold.append(start.duration(to: .now))
            // Simulate the reload notification after a CLI append.
            _ = try s.ledger()
        }
        print("Full ledger median save, reused store", warm.sorted()[2], "fresh store", cold.sorted()[2])
        let updated = try s.ledger()
        XCTAssertEqual(updated.total.requests, 5010)
        XCTAssertEqual(updated.history.count, 500)
        XCTAssertEqual(updated.usageEvents?.count, 5000)
        XCTAssertEqual(updated.history.first?.id, "cold-4")
    }

    func testCancelledAppendWhileCLIHasLockDoesNotWrite() async throws {
        let s = store
        let saved = try s.record { $0.append(entry("original")) }
        let file = root.appending(path: "ledger.json.lock")
        let fd = open(file.path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        let value = entry("cancelled")
        let task = Task { try await s.append(value) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled write completed")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try s.ledger().history, saved.history)
    }

    func testConcurrentAsyncAppendsAndCLIWritesKeepEveryEntry() async throws {
        let s = store
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<12 {
                let item = entry("\(n)")
                group.addTask {
                    if n.isMultiple(of: 3) {
                        try s.record { $0.append(item) }
                    } else {
                        _ = try await s.append(item)
                    }
                }
            }
            try await group.waitForAll()
        }
        let history = try s.ledger().history
        XCTAssertEqual(Set(history.map(\.id)), Set((0..<12).map(String.init)))
    }

    @MainActor func testMeterDoesNotInvalidateSessionForEachSample() {
        let s = Session(store: store)
        var notifications = 0
        let observer = s.objectWillChange.sink { notifications += 1 }
        defer { observer.cancel() }
        for n in 0..<200 {
            s.voice.sample(power: -23, time: Double(n) / 20)
        }
        XCTAssertEqual(notifications, 0)
        XCTAssertGreaterThan(s.voice.level, 0.8)
        XCTAssertEqual(s.voice.time, "0:09")
        s.voice.sample(power: -.infinity, time: .nan)
        XCTAssertEqual(s.voice.time, "0:09")
        s.historyQuery = "check observer"
        XCTAssertGreaterThan(notifications, 0)
    }

    @MainActor func testModelSummarySeparatesStagesAndBillingAndInvalidatesAfterReset() {
        let session = Session(store: store)
        let paid = Billing(path: .meteredAPI, provider: "gemini")
        let name = "gemini-2.5-flash"
        func summary(_ billing: Billing, audio: Bool = true) -> ModelStats.Summary {
            session.modelSummary("gemini", name, audio: audio, billing: billing)
        }
        XCTAssertEqual(summary(paid).estimate.basis, .baseline)
        let events = [900, 600, 800].map { ms in
            Usage(
                backend: "gemini", model: name, inputTokens: 2000, audioInputTokens: 2000,
                totalTokens: 2000, audioSeconds: 30, billing: paid, stage: .transcription, latencyMs: ms)
        }
        session.ledger.append(entry("test", usages: events))
        XCTAssertEqual(summary(paid).latency.medianMs, 800)
        XCTAssertEqual(summary(paid).estimate.pickerBasis, "Observed")
        XCTAssertTrue(summary(paid).estimate.pickerPrice.hasPrefix("$"))
        XCTAssertEqual(summary(.unknown).estimate.pickerPrice, "Unpriced")
        XCTAssertEqual(summary(Billing(path: .local)).estimate.pickerPrice, "$0.00")
        XCTAssertEqual(summary(paid).estimate.basis, .observed)
        XCTAssertEqual(summary(Billing(path: .local)).estimate.basis, .zeroMetered)
        XCTAssertNil(summary(paid, audio: false).latency.medianMs)
        session.ledger.resetUsage()
        XCTAssertNil(summary(paid).latency.medianMs)
        XCTAssertEqual(summary(paid).estimate.pickerBasis, "Baseline")
        XCTAssertEqual(summary(paid).estimate.basis, .baseline)
    }

    func testAppleModelSelectionUsesLanguageAcrossRegionalLocales() {
        var ledger = Ledger()
        let names = ["Dictation · en_US", "Dictation · sv-SE", "Apple Intelligence"]
        let calls = names.enumerated().map { index, model in
            Usage(backend: "apple", model: model, stage: index < 2 ? .transcription : .postprocess)
        }
        ledger.append(entry("local", usages: calls))
        XCTAssertEqual(ledger.appleSpeechModel(language: "en"), names[0])
        XCTAssertEqual(ledger.appleSpeechModel(language: "sv"), names[1])
        XCTAssertEqual(ledger.appleSpeechModel(language: "auto"), names[1])
    }
}
