import Foundation

enum UsagePeriod: String, CaseIterable {
    case all, today
    case week = "7d"
    case month = "30d"

    var title: String {
        switch self {
        case .all: "All time"
        case .today: "Today"
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        }
    }

    func cutoff(now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .all: nil
        case .today: calendar.startOfDay(for: now)
        case .week: now.addingTimeInterval(-7 * 86400)
        case .month: now.addingTimeInterval(-30 * 86400)
        }
    }

    func report(_ ledger: Ledger, now: Date = Date(), calendar: Calendar = .current) -> UsageReport {
        report(
            totals: ledger.usage, events: ledger.usageEvents ?? [],
            latestEvictedUsageMs: ledger.latestEvictedUsageMs, now: now, calendar: calendar)
    }

    func report(
        totals: [Usage], events: [Usage], latestEvictedUsageMs: Int64?,
        now: Date = Date(), calendar: Calendar = .current
    ) -> UsageReport {
        let start = cutoff(now: now, calendar: calendar).map { Int64(($0.timeIntervalSince1970 * 1000).rounded(.up)) }
        var models = [String: ModelUsage]()
        // Match Ledger.append's exact identifiers when reconciling lifetime totals.
        // Only the displayed model rows combine spelling and case variants.
        var tracked = [String: Usage]()

        func add(_ usage: Usage, billing: Billing) {
            let name = usage.model.trimmed
            let model = name.isEmpty ? usage.backend : name
            let key = model.lowercased()
            models[key, default: ModelUsage(model)].add(usage, billing: billing)
        }

        for event in events {
            if let start {
                guard let timestamp = event.eventDateMs, timestamp >= start else { continue }
            } else {
                tracked[event.id, default: .empty].add(event)
            }
            add(event, billing: event.billing ?? .unknown)
        }
        // All-time counters predate events and survive the event limit.
        // Price only events with attribution and keep the remaining counters once.
        if self == .all {
            for total in totals {
                let remainder = total.subtracting(tracked[total.id] ?? .empty)
                if remainder.requests > 0 || remainder.totalTokens > 0 { add(remainder, billing: .unknown) }
            }
        }
        let truncated =
            start.map { cutoff in
                if let latestEvictedUsageMs { return latestEvictedUsageMs >= cutoff }
                // Older ledgers lack the eviction marker. Warn conservatively when
                // this period reaches the oldest retained event and calls are missing.
                return events.count == Ledger.eventLimit && (events.first?.eventDateMs ?? cutoff) >= cutoff
                    && totals.reduce(0) { $0 + $1.requests } > events.reduce(0) { $0 + $1.requests }
            } ?? false
        return UsageReport(
            periodTruncated: truncated,
            models: models.values.sorted {
                if $0.usage.totalTokens != $1.usage.totalTokens { return $0.usage.totalTokens > $1.usage.totalTokens }
                if $0.usage.requests != $1.usage.requests { return $0.usage.requests > $1.usage.requests }
                return $0.usage.model < $1.usage.model
            })
    }
}

extension Usage {
    static var empty: Usage { Usage(backend: "", model: "", requests: 0, lastUsed: "") }

    fileprivate func subtracting(_ other: Usage) -> Usage {
        var result = self
        result.requests = max(0, requests - other.requests)
        result.inputTokens = max(0, inputTokens - other.inputTokens)
        result.audioInputTokens = max(0, audioInputTokens - other.audioInputTokens)
        result.textInputTokens = max(0, textInputTokens - other.textInputTokens)
        result.outputTokens = max(0, outputTokens - other.outputTokens)
        result.totalTokens = max(0, totalTokens - other.totalTokens)
        result.cachedInputTokens = max(0, (cachedInputTokens ?? 0) - (other.cachedInputTokens ?? 0))
        result.audioSeconds = max(0, audioSeconds - other.audioSeconds)
        return result
    }
}

struct UsageCost {
    enum Status: String {
        case empty, priced, partial, unpriced
        case zeroMetered = "zero_metered"
    }

    let periodTruncated: Bool
    init(periodTruncated: Bool = false) { self.periodTruncated = periodTruncated }

    private(set) var usd = 0.0
    private(set) var metered = 0
    private(set) var priced = 0
    private(set) var local = 0
    private(set) var subscription = 0
    private(set) var unpriced = 0
    private(set) var unpricedTokens = 0
    private(set) var missingPriceOrUsage = false
    private(set) var unknownPath = false
    var nonMetered: Int { local + subscription }

    var status: Status {
        if periodTruncated { return priced > 0 || nonMetered > 0 ? .partial : .unpriced }
        if unpriced > 0 { return priced > 0 ? .partial : .unpriced }
        if priced > 0 { return .priced }
        return nonMetered > 0 ? .zeroMetered : .empty
    }

    var display: String {
        switch status {
        case .empty: "—"
        case .priced, .zeroMetered: ModelPricing.usd(usd)
        case .partial: ModelPricing.usd(usd) + "+"
        case .unpriced: "Unpriced".localized
        }
    }

    var detail: String {
        var parts = [String]()
        if periodTruncated {
            parts.append("Period totals may be incomplete. Vox keeps dates for the latest 5,000 calls.".localized)
        }
        if unpriced > 0 {
            parts.append(String(format: "%lld unpriced".localized, Int64(unpriced)))
            if missingPriceOrUsage { parts.append("Missing rate or usage data".localized) }
            if unknownPath { parts.append("Unknown billing path or older usage".localized) }
        }
        if local > 0 { parts.append(String(format: "%lld local ($0 metered API)".localized, Int64(local))) }
        if subscription > 0 {
            parts.append(String(format: "%lld subscription/OAuth CLI ($0 metered API)".localized, Int64(subscription)))
        }
        return parts.joined(separator: " · ")
    }

    var note: String {
        let estimate = "Estimates use Probe rates. Providers determine actual charges.".localized
        let partial = status == .partial ? "Partial estimate".localized : ""
        return [estimate, partial, detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    mutating func record(_ usage: Usage, billing: Billing) {
        switch billing.path {
        case .local: local += usage.requests
        case .subscription: subscription += usage.requests
        case .meteredAPI:
            metered += usage.requests
            if let estimate = ModelPricing.lookup(billing.provider, usage.model)?.estimate(usage) {
                priced += usage.requests
                usd += estimate
            } else {
                missingPriceOrUsage = true
                unpriced += max(1, usage.requests)
                unpricedTokens += usage.totalTokens
            }
        case .unknown:
            unknownPath = true
            unpriced += max(1, usage.requests)
            unpricedTokens += usage.totalTokens
        }
    }

    mutating func add(_ other: UsageCost) {
        usd += other.usd
        metered += other.metered
        priced += other.priced
        local += other.local
        subscription += other.subscription
        unpriced += other.unpriced
        unpricedTokens += other.unpricedTokens
        missingPriceOrUsage = missingPriceOrUsage || other.missingPriceOrUsage
        unknownPath = unknownPath || other.unknownPath
    }
}

struct ModelUsage: Identifiable {
    private(set) var usage: Usage
    private(set) var backends = Set<String>()
    private(set) var cost = UsageCost()
    var id: String { usage.model.lowercased() }
    var backendLabel: String { backends.sorted().joined(separator: ", ") }

    init(_ model: String) {
        usage = .empty
        usage.model = model
    }

    mutating func add(_ event: Usage, billing: Billing) {
        usage.add(event)
        backends.insert(event.backend)
        cost.record(event, billing: billing)
    }
}

struct UsageReport {
    let periodTruncated: Bool
    let models: [ModelUsage]
    var total: Usage { models.reduce(into: .empty) { $0.add($1.usage) } }
    var cost: UsageCost { models.reduce(into: UsageCost(periodTruncated: periodTruncated)) { $0.add($1.cost) } }
}

struct ModelHourlyEstimate {
    enum Basis {
        case observed, minuteRate, baseline, insufficientData, zeroMetered, unpriced
    }
    let basis: Basis
    let usd: Double?
    let summary: String
    let details: String

    static func calculate(
        backend: String, model: String, audio: Bool, billing: Billing, events: [Usage]
    ) -> ModelHourlyEstimate {
        func result(_ basis: Basis, _ summary: String, _ details: String, usd: Double? = nil) -> Self {
            Self(basis: basis, usd: usd, summary: summary, details: details)
        }
        if billing.path == .local {
            return result(
                .zeroMetered, "$0 metered API cost (local)".localized,
                "This runs locally without metered API charges.".localized, usd: 0)
        }
        if billing.path == .subscription {
            return result(
                .zeroMetered, "$0 metered API cost (subscription/OAuth CLI)".localized,
                "This usage is covered by your CLI plan. Its tokens still count in Usage.".localized, usd: 0)
        }
        guard billing.path == .meteredAPI else {
            return result(
                .unpriced, "Unpriced (unknown billing path)".localized,
                "Vox cannot identify a metered rate for this endpoint or CLI login.".localized)
        }
        guard let pricing = ModelPricing.lookup(billing.provider, model) else {
            return result(
                .unpriced, "Unpriced (rate unavailable)".localized,
                "The Probe pricing catalog has no rate for this model.".localized)
        }
        let rate = String(format: "Raw Probe rate in USD %@.".localized, pricing.hint(audioInput: audio))
        if pricing.audioOnly && !audio {
            return result(
                .unpriced, "Unpriced (audio speech recognition only)".localized,
                rate + " " + "This model has no text post-processing rate.".localized)
        }
        if audio && !pricing.supportsAudio {
            return result(
                .unpriced, "Unpriced (text-only model)".localized,
                rate + " " + "This model has no audio transcription rate.".localized)
        }
        let estimateNote = "Active time uses the audio clip duration. This estimate excludes idle and wall-clock time."
            .localized
        let display = "Est. %@ / active hr".localized
        if let minute = pricing.minute, pricing.output == nil {
            let usd = minute * 60
            let amount = (pricing.approximateMinute ? "~" : "") + ModelPricing.usd(usd)
            return result(
                .minuteRate, String(format: display, amount),
                rate + " " + "Basis assumes 60 minutes of active speech at the per-minute rate.".localized
                    + " " + estimateNote, usd: usd)
        }

        var calls = 0
        var active = 0.0
        var cost = 0.0
        var input = 0
        var output = 0
        let match = model.trimmed.lowercased()
        for event in events
        where event.backend == backend && event.model.trimmed.lowercased() == match
            && event.billing == billing && event.isAudio == audio
        {
            let seconds = event.activeSeconds.flatMap { $0 > 0 ? $0 : nil } ?? event.audioSeconds
            guard seconds > 0, let estimatedCost = pricing.estimate(event) else { continue }
            calls += event.requests
            active += seconds
            cost += estimatedCost
            input +=
                event.inputTokens > 0
                ? event.inputTokens
                : max(event.audioInputTokens + event.textInputTokens, event.cachedInputTokens ?? 0)
            output += event.outputTokens
        }
        if calls >= 3 && active >= 60 {
            let hours = active / 3600
            let usd = cost / hours
            let amount = String(format: "Est. %@ / active hr (observed)".localized, ModelPricing.usd(usd))
            let basis = String(
                format:
                    "Basis uses %lld calls and %@ of active speech, with %@ input and %@ output tokens per active hour."
                    .localized,
                Int64(calls), Duration.seconds(active).formatted(.time(pattern: .minuteSecond)),
                (Double(input) / hours).formatted(.number.precision(.fractionLength(0))),
                (Double(output) / hours).formatted(.number.precision(.fractionLength(0))))
            return result(.observed, amount, [rate, basis, estimateNote].joined(separator: " "), usd: usd)
        }
        let minimum = "An observed estimate requires 3 priced calls and at least 1 minute of active speech.".localized
        if let baseline = pricing.baseline(audioInput: audio) {
            let assumption: String
            if let output = baseline.outputTokens, baseline.audioTokens > 0 && baseline.textTokens > 0 {
                assumption = String(
                    format: "Baseline assumes %@ audio input, %@ text input and %@ output tokens per active hour."
                        .localized,
                    baseline.audioTokens.formatted(), baseline.textTokens.formatted(), output.formatted())
            } else if let output = baseline.outputTokens {
                assumption = String(
                    format: "Baseline assumes %@ input and %@ output tokens per active hour.".localized,
                    (baseline.audioTokens + baseline.textTokens).formatted(), output.formatted())
            } else {
                assumption = "Example uses 60 minutes of speech at the Probe per-minute rate.".localized
            }
            return result(
                .baseline,
                String(format: "Est. ~%@ / active hr (baseline)".localized, ModelPricing.usd(baseline.usd)),
                [rate, assumption, minimum, estimateNote].joined(separator: " "), usd: baseline.usd)
        }
        return result(
            .insufficientData, "Not enough active usage data yet".localized,
            [rate, minimum, estimateNote].joined(separator: " "))
    }
}
