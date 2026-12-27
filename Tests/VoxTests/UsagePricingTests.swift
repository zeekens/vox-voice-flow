import Foundation
import XCTest

@testable import Vox

final class UsagePricingTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_797_343_200)  // 2026-12-15 14:00 UTC

    private func call(
        _ backend: String, _ model: String, _ path: BillingPath, audio: Int = 0, text: Int = 0,
        cached: Int = 0, out: Int = 0, duration: Double = 0, active: Double? = nil, date: Date? = nil
    ) -> Usage {
        var billing = Billing.forBackend(
            backend, config: Config(), environment: [:], home: URL(filePath: "/nonexistent"))
        billing.path = path
        return Usage(
            backend: backend, model: model, inputTokens: audio + text, audioInputTokens: audio, textInputTokens: text,
            outputTokens: out, totalTokens: audio + text + out, audioSeconds: duration, cachedInputTokens: cached,
            activeSeconds: active, billing: billing, lastUsed: (date ?? now).ISO8601Format())
    }

    private func entry(_ calls: [Usage]) -> Entry {
        Entry(
            modeId: "clean", modeName: "Clean", language: "en", transcriptionBackend: "apple",
            postProcessBackend: "none", usages: calls)
    }

    private func prices(_ calls: [Usage], period: UsagePeriod = .all) -> UsageReport {
        var ledger = Ledger()
        ledger.append(entry(calls))
        return period.report(ledger, now: now)
    }

    func testMixedBillingPathsKeepTokensAndOnlyChargeMeteredAPI() throws {
        let gemini = "gemini-2.5-flash"
        let openai = "gpt-4o-mini-transcribe"
        let report = prices([
            call("gemini", gemini, .meteredAPI, audio: 100_000, text: 50_000, out: 10_000, duration: 30),
            call("agy", gemini, .subscription, text: 95_000, out: 5_000, duration: 20),
            call("gemini", gemini, .local, text: 10_000, out: 1_000),
            call("codex", openai, .meteredAPI, audio: 100_000, out: 20_000),
            call("codex", openai, .subscription, audio: 100_000, out: 20_000),
        ])
        XCTAssertEqual(report.total.requests, 5)
        XCTAssertEqual(report.total.totalTokens, 511_000)
        XCTAssertEqual(report.cost.status, .priced)
        XCTAssertEqual(report.cost.usd, 0.540, accuracy: 1e-9)
        XCTAssertEqual(report.cost.nonMetered, 3)
        let geminiRow = try XCTUnwrap(report.models.first { $0.id == gemini })
        XCTAssertEqual(geminiRow.cost.usd, 0.140, accuracy: 1e-9)
        XCTAssertEqual(geminiRow.usage.totalTokens, 271_000)
        XCTAssertEqual(geminiRow.backends, ["agy", "gemini"])
        let openaiRow = try XCTUnwrap(report.models.first { $0.id == openai })
        XCTAssertEqual(openaiRow.cost.usd, 0.400, accuracy: 1e-9)
        XCTAssertEqual(openaiRow.usage.totalTokens, 240_000)
        let zero = prices([call("agy", gemini, .subscription, text: 100)])
        XCTAssertEqual(zero.cost.status, .zeroMetered)
        XCTAssertEqual(zero.cost.usd, 0)
        XCTAssertEqual(zero.total.totalTokens, 100)
    }

    func testCachedTokensAndDurationRates() throws {
        let name = "gemini-2.5-flash"
        let rate = try XCTUnwrap(ModelPricing.lookup("gemini", name))
        let text = call("gemini", name, .meteredAPI, text: 1_000_000, cached: 400_000, out: 100_000)
        XCTAssertEqual(try XCTUnwrap(rate.estimate(text)), 0.46, accuracy: 1e-9)
        var audio = call("gemini", name, .meteredAPI, audio: 1_000_000, cached: 400_000, out: 100_000, duration: 60)
        audio.audioInputTokens = 0  // Some responses report only total input and duration.
        XCTAssertEqual(try XCTUnwrap(rate.estimate(audio)), 0.95, accuracy: 1e-9)
        let whisper = call("openai", "whisper-1", .meteredAPI, duration: 120)
        XCTAssertEqual(prices([whisper]).cost.usd, 0.012, accuracy: 1e-9)
        let parsed = Usage.tokens(
            [
                "promptTokenCount": 100, "cachedContentTokenCount": 40, "candidatesTokenCount": 15,
                "thoughtsTokenCount": 5,
            ],
            backend: "gemini", model: name)
        XCTAssertEqual(parsed.cachedInputTokens, 40)
        XCTAssertEqual(parsed.outputTokens, 20)
        XCTAssertEqual(parsed.totalTokens, 120)
        let codex = Commands.parseCodex(
            #"{"usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":20}}"#,
            errorLog: "", model: "fixture")
        XCTAssertEqual(codex.usage.cachedInputTokens, 40)
        XCTAssertEqual(codex.usage.textInputTokens, 60)
    }

    func testUnpricedAndPartialCoverUnknownPathsMissingRatesAndTelemetry() {
        let model = "gpt-4o-mini-transcribe"
        let unknown = call("openai", model, .unknown, audio: 100_000, out: 10_000)
        let missing = call("gemini", "custom-unlisted-model", .meteredAPI, text: 55_000)
        var totalOnly = call("gemini", "gemini-2.5-flash", .meteredAPI, duration: 30)
        totalOnly.totalTokens = 5000
        let unpriced = prices([unknown, missing, totalOnly])
        XCTAssertEqual(unpriced.cost.status, .unpriced)
        XCTAssertEqual(unpriced.cost.display, "Unpriced")
        XCTAssertEqual(unpriced.cost.unpriced, 3)
        XCTAssertTrue(unpriced.cost.unknownPath)
        XCTAssertTrue(unpriced.cost.missingPriceOrUsage)
        XCTAssertEqual(unpriced.cost.unpricedTokens, 170_000)
        let partial = prices([call("openai", model, .meteredAPI, audio: 100_000, out: 10_000), unknown])
        XCTAssertEqual(partial.models.count, 1)
        XCTAssertEqual(partial.models.first?.cost.status, .partial)
        XCTAssertEqual(partial.cost.status, .partial)
        XCTAssertEqual(partial.cost.display, "$0.350+")
        XCTAssertEqual(partial.cost.unpriced, 1)
    }

    func testLegacyLedgerReconcilesAndResetsWithoutTouchingHistory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root: root)
        let model = "gpt-4o-mini-transcribe"
        let legacy = Usage(
            backend: "openai", model: model, requests: 3, inputTokens: 360_000, outputTokens: 30_000,
            totalTokens: 390_000)
        try store.record { $0.usage = [legacy] }
        let old = try store.ledger()
        XCTAssertNil(old.usageEvents)
        XCTAssertEqual(UsagePeriod.all.report(old, now: now).cost.status, .unpriced)
        let priced = call("openai", model, .meteredAPI, audio: 100_000, out: 10_000)
        try store.record { $0.append(entry([priced])) }
        let updated = try store.ledger()
        let report = UsagePeriod.all.report(updated, now: now)
        XCTAssertEqual(updated.usageEvents?.first?.billing?.path, .meteredAPI)
        XCTAssertEqual(report.total.requests, 4)
        XCTAssertEqual(report.total.totalTokens, 500_000)
        XCTAssertEqual(report.cost.status, .partial)
        XCTAssertEqual(report.cost.unpriced, 3)
        XCTAssertEqual(report.cost.usd, 0.35, accuracy: 1e-9)
        XCTAssertEqual(UsagePeriod.today.report(updated, now: now).total.totalTokens, 110_000)
        try store.record { $0.resetUsage() }
        let reset = try store.ledger()
        XCTAssertTrue(reset.usage.isEmpty)
        XCTAssertNil(reset.usageEvents)
        XCTAssertEqual(reset.history.count, 1)
        XCTAssertEqual(UsagePeriod.all.report(reset).cost.status, .empty)
    }

    func testLegacyAndNewModelSpellingsKeepBothLifetimeCounters() {
        var ledger = Ledger()
        ledger.usage = [Usage(backend: "gemini", model: "Gemini-2.5-Flash", inputTokens: 100, totalTokens: 100)]
        ledger.append(entry([call("gemini", "gemini-2.5-flash", .meteredAPI, text: 100)]))
        let report = UsagePeriod.all.report(ledger, now: now)
        XCTAssertEqual(report.models.count, 1)
        XCTAssertEqual(report.total.requests, 2)
        XCTAssertEqual(report.total.totalTokens, 200)
        XCTAssertEqual(report.cost.status, .partial)
        XCTAssertEqual(report.cost.unpricedTokens, 100)
        XCTAssertEqual(report.cost.priced, 1)
        XCTAssertEqual(UsagePeriod.today.report(ledger, now: now).total.totalTokens, 100)
    }

    func testEventLimitPreservesLifetimeCounters() {
        let usage = call("apple", "On-device", .local, text: 12)
        let report = prices(Array(repeating: usage, count: 5001))
        XCTAssertEqual(report.total.requests, 5001)
        XCTAssertEqual(report.total.totalTokens, 60_012)
        XCTAssertEqual(report.cost.local, 5000)
        XCTAssertEqual(report.cost.unpriced, 1)
    }

    func testPeriodCoverageSurvivesPersistenceAndReset() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root: root)
        let date = Date()
        let old = call("openai", "whisper-1", .meteredAPI, duration: 60, date: date.addingTimeInterval(-10 * 86400))
        let recent = call("openai", "whisper-1", .meteredAPI, duration: 60, date: date)
        var ledger = Ledger()
        ledger.append(entry([old] + Array(repeating: recent, count: Ledger.eventLimit - 1)))
        XCTAssertFalse(UsagePeriod.month.report(ledger, now: date).periodTruncated)
        ledger.append(entry([recent]))
        _ = try store.record { $0 = ledger }
        let report = try store.usageReport(.month)
        XCTAssertTrue(report.periodTruncated)
        XCTAssertEqual(report.total.requests, 5000)
        XCTAssertEqual(report.cost.status, .partial)
        XCTAssertTrue(report.cost.detail.contains("5,000"))
        XCTAssertFalse(try store.usageReport(.week).periodTruncated)
        XCTAssertEqual(try store.usageReport(.week).cost.status, .priced)
        XCTAssertEqual(try store.usageReport(.all).total.requests, 5001)
        XCTAssertFalse(try store.usageReport(.all).periodTruncated)
        let reloaded = try Store(root: root).ledger()
        XCTAssertTrue(UsagePeriod.month.report(reloaded, now: date).periodTruncated)
        var legacy = try XCTUnwrap(try CLI.encoded(reloaded) as? JSON)
        legacy.removeValue(forKey: "latestEvictedUsageMs")
        let older = try JSONDecoder().decode(Ledger.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertTrue(UsagePeriod.month.report(older, now: date).periodTruncated)
        try store.record { $0.resetUsage() }
        XCTAssertFalse(try store.usageReport(.month).periodTruncated)
        XCTAssertNil(try store.ledger().latestEvictedUsageMs)
    }

    func testModalityOnlyMetadataIncludesCachedInputOnce() throws {
        let data: JSON = ["audio_tokens": 200, "text_tokens": 11, "cached_tokens": 5, "output_tokens": 7]
        let u = Usage.tokens(data, backend: "gemini", model: "gemini-2.0-flash")
        XCTAssertEqual(u.inputTokens, 211)
        XCTAssertEqual(u.totalTokens, 218)
        let rate = try XCTUnwrap(ModelPricing.lookup(u.backend, u.model))
        XCTAssertEqual(
            try XCTUnwrap(rate.estimate(u)), (200 * 0.7 + 6 * 0.1 + 5 * 0.025 + 7 * 0.4) / 1e6,
            accuracy: 1e-12)
        let parts: [JSON] = [["modality": "AUDIO", "tokenCount": 200], ["modality": "TEXT", "tokenCount": 11]]
        let split = Usage.tokens(
            ["promptTokensDetails": parts, "candidatesTokenCount": 7],
            backend: u.backend, model: u.model)
        XCTAssertEqual(split.inputTokens, 211)
        XCTAssertEqual(split.totalTokens, 218)
    }

    func testPartialTokenBreakdownsStayUnpricedAndOutOfObservedRates() throws {
        let model = "gemini-2.0-flash"
        let billing = Billing(path: .meteredAPI, provider: "gemini")
        let data: [JSON] = [
            ["totalTokenCount": 1000, "cachedContentTokenCount": 100],
            ["totalTokenCount": 1000, "candidatesTokenCount": 100],
            ["totalTokenCount": 1000, "promptTokenCount": 100],
        ]
        let incomplete = data.map { metadata in
            var usage = Usage.tokens(metadata, backend: "gemini", model: model, duration: 30)
            usage.billing = billing
            usage.stage = .transcription
            return usage
        }
        let report = prices(incomplete)
        XCTAssertEqual(report.total.totalTokens, 3000)
        XCTAssertEqual(report.cost.status, .unpriced)
        XCTAssertEqual(report.cost.unpricedTokens, 3000)
        XCTAssertEqual(report.cost.usd, 0)
        XCTAssertEqual(report.cost.priced, 0)
        let valid = call("gemini", model, .meteredAPI, audio: 100, duration: 30)
        let mixed = prices(incomplete + [valid])
        XCTAssertEqual(mixed.cost.status, .partial)
        XCTAssertEqual(mixed.cost.priced, 1)
        let estimate = ModelHourlyEstimate.calculate(
            backend: "gemini", model: model, audio: true,
            billing: billing, events: incomplete + [valid])
        XCTAssertEqual(estimate.basis, .baseline)
        let minute = try XCTUnwrap(ModelPricing.lookup("openai", "whisper-1"))
        XCTAssertEqual(try XCTUnwrap(minute.estimate(incomplete[0])), 0.003, accuracy: 1e-9)
    }

    func testAggregateOnlyTranscriptionUsesAudioRateAndReportedSeconds() throws {
        let name = "gemini-2.0-flash"
        var u = call("gemini", name, .meteredAPI, active: 0)
        u.stage = .transcription
        u.inputTokens = 100_000
        u.totalTokens = u.inputTokens
        XCTAssertEqual(prices([u]).cost.usd, 0.07, accuracy: 1e-9)
        u.audioSeconds = 20
        let hourly = ModelHourlyEstimate.calculate(
            backend: u.backend, model: name, audio: true,
            billing: try XCTUnwrap(u.billing), events: [u, u, u])
        XCTAssertEqual(hourly.basis, .observed)
        XCTAssertEqual(try XCTUnwrap(hourly.usd), 12.60, accuracy: 1e-9)
    }

    func testHourlyDetailsExposeMixedInputAssumptionsAndRawRates() throws {
        let rate = try XCTUnwrap(ModelPricing.lookup("gemini", "gemini-2.0-flash-lite"))
        XCTAssertTrue(rate.hint(audioInput: true).contains("$0.075/1M in"))
        XCTAssertTrue(rate.hint(audioInput: true).contains("$0.01875/1M cached text in"))
        let example = ModelHourlyEstimate.calculate(
            backend: "gemini", model: "gemini-2.0-flash", audio: true,
            billing: Billing(path: .meteredAPI, provider: "gemini"), events: [])
        XCTAssertEqual(try XCTUnwrap(example.usd), 0.0708, accuracy: 1e-9)
        for part in [
            "$0.70/1M audio in", "$0.10/1M text in", "$0.40/1M out",
            90_000.formatted() + " audio input", 30_000.formatted() + " text input",
            12_000.formatted() + " output",
        ] {
            XCTAssertTrue(example.details.contains(part), example.details)
        }
    }

    func testPeriodsUseCallDatesAndLocalMidnight() {
        func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }
        let calls = [
            call("openai", "gpt-4o-mini-transcribe", .meteredAPI, audio: 100_000, out: 20_000),
            call("gemini", "gemini-2.5-flash", .meteredAPI, audio: 100_000, out: 10_000, date: daysAgo(3)),
            call("agy", "gemini-2.5-flash", .subscription, text: 50_000, out: 5000, date: daysAgo(3)),
            call("openai", "whisper-1", .meteredAPI, duration: 120, date: daysAgo(15)),
            call("openai", "gpt-4o-transcribe", .meteredAPI, audio: 100_000, date: daysAgo(45)),
        ]
        let expected: [(UsagePeriod, Int, Double)] =
            [(.today, 1, 0.400), (.week, 3, 0.525), (.month, 4, 0.537), (.all, 5, 1.137)]
        for (period, count, dollars) in expected {
            let report = prices(calls, period: period)
            XCTAssertEqual(report.total.requests, count)
            XCTAssertEqual(report.cost.usd, dollars, accuracy: 1e-9)
        }
        let nearMidnight = ISO8601DateFormatter().date(from: "2026-12-14T23:30:00Z")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        var ledger = Ledger()
        ledger.append(entry([call("apple", "On-device", .local, date: nearMidnight)]))
        XCTAssertEqual(UsagePeriod.today.report(ledger, now: now, calendar: calendar).total.requests, 1)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(UsagePeriod.today.report(ledger, now: now, calendar: calendar).total.requests, 0)
    }

    @MainActor func testUsageCacheFollowsTimeAndLedgerChangesAndAcceptsLegacyDates() throws {
        let session = Session()
        let speech = call("openai", "whisper-1", .meteredAPI, duration: 60, date: now)
        session.ledger.append(entry([speech]))
        XCTAssertEqual(session.ledger.usageEvents?.first?.timestampUtcMs, Int64(now.timeIntervalSince1970 * 1000))
        XCTAssertEqual(session.usageReport(.today, now: now).total.requests, 1)
        XCTAssertEqual(session.usageReport(.today, now: now.addingTimeInterval(86400)).total.requests, 0)
        let week = now.addingTimeInterval(7 * 86400)
        XCTAssertEqual(session.usageReport(.week, now: week).total.requests, 1)
        XCTAssertEqual(session.usageReport(.week, now: week.addingTimeInterval(1)).total.requests, 0)
        var legacy = try XCTUnwrap(try CLI.encoded(session.ledger) as? JSON)
        legacy["usageEvents"] = try CLI.encoded([speech])
        let old = try JSONDecoder().decode(Ledger.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.usageEvents?.first?.timestampUtcMs)
        XCTAssertEqual(UsagePeriod.today.report(old, now: now).total.requests, 1)
        session.ledger.resetUsage()
        XCTAssertEqual(session.usageReport(.today, now: now).total.requests, 0)
        session.ledger.append(entry([speech, speech]))
        XCTAssertEqual(session.usageReport(.today, now: now).total.requests, 2)
    }

    func testHourlyBasisExcludesIdleTimeAndOtherBillingPaths() throws {
        let model = "gpt-4o-mini-transcribe"
        let billing = Billing(path: .meteredAPI, provider: "openai")
        func estimate(_ events: [Usage]) -> ModelHourlyEstimate {
            .calculate(backend: "openai", model: model, audio: true, billing: billing, events: events)
        }
        let example = estimate([])
        XCTAssertEqual(example.basis, .baseline)
        XCTAssertEqual(try XCTUnwrap(example.usd), 0.18, accuracy: 1e-9)
        XCTAssertTrue(example.details.contains("$3.00/1M audio in"))
        XCTAssertTrue(example.summary.contains("baseline"))
        let compact = call("openai", model, .meteredAPI, audio: 10_000, out: 2000, duration: 30)
        let distant = (0..<3).map {
            call(
                "openai", model, .meteredAPI, audio: 10_000, out: 2000, duration: 30,
                date: now.addingTimeInterval(Double($0) * -120 * 3600))
        }
        let sameID = call("openai", model, .unknown, audio: 100_000, out: 20_000, duration: 120)
        let otherBackend = call("codex", model, .meteredAPI, audio: 100_000, out: 20_000, duration: 120)
        XCTAssertEqual(estimate([compact, compact, sameID, otherBackend]).basis, .baseline)
        let observed = estimate(distant + [sameID, otherBackend])
        XCTAssertEqual(observed.basis, .observed)
        XCTAssertEqual(try XCTUnwrap(observed.usd), 4.8, accuracy: 1e-9)
        XCTAssertEqual(observed.usd, estimate([compact, compact, compact]).usd)
        XCTAssertTrue(observed.details.contains("3 calls"))
    }

    func testHourlyTextStageUsesSpeechDurationInsteadOfIdleTime() throws {
        let name = "gemini-2.5-flash"
        let billing = Billing(path: .meteredAPI, provider: "gemini")
        let manual = call("gemini", name, .meteredAPI, text: 10_000, out: 1000)
        func hourly(_ model: String, _ events: [Usage], billing: Billing = billing) -> ModelHourlyEstimate {
            .calculate(backend: "gemini", model: model, audio: false, billing: billing, events: events)
        }
        let baseline = hourly(name, [manual, manual, manual])
        XCTAssertEqual(baseline.basis, .baseline)
        XCTAssertEqual(try XCTUnwrap(baseline.usd), 0.0426, accuracy: 1e-9)
        let post = call("gemini", name, .meteredAPI, text: 10_000, out: 1000, active: 20)
        XCTAssertEqual(try XCTUnwrap(hourly(name, [post, post, post]).usd), 0.99, accuracy: 1e-9)
        XCTAssertEqual(hourly("gemini-3.5-transcribe", []).basis, .unpriced)
        XCTAssertEqual(hourly("unlisted", []).basis, .unpriced)
        XCTAssertEqual(hourly(name, [], billing: .unknown).basis, .unpriced)
        let oauth = hourly(name, [], billing: Billing(path: .subscription, provider: "gemini"))
        XCTAssertEqual(oauth.basis, .zeroMetered)
        XCTAssertTrue(oauth.summary.contains("$0 metered API cost"))
    }

    func testBillingAttributionUsesEndpointAndCLIAuthFixtures() throws {
        XCTAssertEqual(
            Billing.endpoint("https://api.openai.com/v1/audio/transcriptions", provider: "openai"), .meteredAPI)
        XCTAssertEqual(Billing.endpoint("http://127.0.1.1:8080/v1", provider: "openai"), .local)
        XCTAssertEqual(Billing.endpoint("http://[::1]:8080/v1", provider: "openai"), .local)
        XCTAssertEqual(Billing.endpoint("https://api.openai.com.proxy.example/v1", provider: "openai"), .unknown)
        XCTAssertEqual(Billing.endpoint("https://proxy.example/v1", provider: "gemini"), .unknown)

        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appending(path: ".codex")
        try Store.prepare(dir)
        func billing(_ backend: String, _ env: [String: String] = [:]) -> BillingPath {
            Billing.forBackend(backend, config: Config(), environment: env, home: home).path
        }
        let auth = dir.appending(path: "auth.json")
        let config = dir.appending(path: "config.toml")
        XCTAssertEqual(billing("codex"), .unknown)
        try Data(#"{"OPENAI_API_KEY":null,"tokens":{"access_token":null}}"#.utf8).write(to: auth)
        XCTAssertEqual(billing("codex"), .unknown)
        try Data(#"{"auth_mode":"chatgpt","tokens":{"access_token":"fixture"}}"#.utf8).write(to: auth)
        XCTAssertEqual(billing("codex"), .subscription)
        XCTAssertEqual(billing("codex", ["CODEX_API_KEY": "fixture"]), .meteredAPI)
        XCTAssertEqual(
            billing("codex", ["CODEX_API_KEY": "fixture", "OPENAI_BASE_URL": "https://proxy.example"]), .unknown)
        try Data("[profiles.dev]\nmodel_provider = \"ollama\"\n".utf8).write(to: config)
        XCTAssertEqual(billing("codex"), .subscription)
        try Data("model_provider = \"ollama\"\n".utf8).write(to: config)
        XCTAssertEqual(billing("codex"), .local)
        try Data("[model_providers.\"openai\"]\nbase_url = \"https://proxy.example/v1\"\n".utf8).write(to: config)
        XCTAssertEqual(billing("codex"), .unknown)
        XCTAssertEqual(billing("agy"), .unknown)
        XCTAssertEqual(billing("agy", ["AGY_AUTH_MODE": "oauth"]), .subscription)
        XCTAssertEqual(billing("agy", ["AGY_API_KEY": "fixture", "AGY_AUTH_MODE": "oauth"]), .meteredAPI)
        XCTAssertEqual(billing("agy", ["AGY_AUTH_MODE": "vertex"]), .unknown)
        XCTAssertEqual(billing("custom"), .unknown)
        XCTAssertEqual(billing("superwhisper"), .local)
    }
    func testWindows42RateCatalogAndStageCompatibility() throws {
        XCTAssertEqual(ModelPricing.lookup("openai", "gpt-5.2-codex-2026-01-03")?.text, 1.75)
        XCTAssertEqual(ModelPricing.lookup("openai", "gpt-realtime-whisper")?.minute, 0.017)
        XCTAssertEqual(ModelPricing.lookup("gemini", "gemini-4-hydrogen-low")?.text, 1.50)
        XCTAssertEqual(ModelPricing.lookup("gemini", "gemini-3-flash-preview-09-2025")?.audio, 1)
        XCTAssertEqual(ModelPricing.lookup("gemini", "gemini-transcribe-live-1")?.audio, 3.50)
        XCTAssertNil(ModelPricing.lookup("gemini", "gemini-3-flash-image-preview"))
        let metered = Billing(path: .meteredAPI, provider: "openai")
        let incompatible = ModelHourlyEstimate.calculate(
            backend: "openai", model: "gpt-5.4", audio: true, billing: metered, events: [])
        XCTAssertEqual(incompatible.basis, .unpriced)
        let tokenAudio = ModelHourlyEstimate.calculate(
            backend: "gemini", model: "gemini-4-hydrogen", audio: true,
            billing: Billing(path: .meteredAPI, provider: "gemini"), events: [])
        XCTAssertEqual(tokenAudio.basis, .baseline)
        XCTAssertEqual(try XCTUnwrap(tokenAudio.usd), 0.27, accuracy: 1e-9)
    }

    func testLatencyMedianAndStageIsolation() throws {
        func sample(_ ms: Int, stage: UsageStage = .transcription, model: String = "gemini-2.5-flash") -> Usage {
            var usage = call("gemini", model, .meteredAPI, text: 120, out: 20)
            usage.stage = stage
            usage.latencyMs = ms
            return usage
        }
        let two = [sample(800), sample(1600)]
        let wrong = [sample(4800, stage: .postprocess), sample(18_000, model: "other")]
        func estimate(_ events: [Usage]) -> ModelLatency {
            ModelLatency.estimate(backend: "gemini", model: "gemini-2.5-flash", audio: true, events: events)
        }
        XCTAssertNil(estimate(two + wrong).medianMs)
        XCTAssertEqual(estimate(two + wrong + [sample(15_000)]).medianMs, 1600)
        XCTAssertEqual(estimate(two + wrong + [sample(15_000), sample(2400)]).medianMs, 2000)
        var ledger = Ledger()
        ledger.append(entry([sample(800)]))
        let decoded = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(decoded.usageEvents?.first?.latencyMs, 800)
        XCTAssertEqual(decoded.usageEvents?.first?.stage, .transcription)
        XCTAssertNil(decoded.usage.first?.latencyMs)
    }

    func testAntigravityProfileFallbackRequiresEvidenceAndRespectsOverride() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let profile = home.appending(path: ".gemini/antigravity")
        try Store.prepare(profile)
        func path(_ environment: [String: String] = [:]) -> BillingPath {
            Billing.forBackend("agy", config: Config(), environment: environment, home: home).path
        }
        XCTAssertEqual(path(), .unknown)
        try Data("fixture".utf8).write(to: profile.appending(path: "installation_id"))
        XCTAssertEqual(path(), .subscription)
        XCTAssertEqual(path(["AGY_HOME": home.appending(path: "custom").path]), .unknown)
        XCTAssertEqual(path(["AGY_API_KEY": "fixture"]), .meteredAPI)
        let auth = home.appending(path: ".agy")
        try Store.prepare(auth)
        try Data(#"{"tokens":{"access_token":null}}"#.utf8).write(to: auth.appending(path: "auth.json"))
        XCTAssertEqual(path(), .unknown)
    }

}
