import Foundation
import Synchronization

// Same Probe rate catalog as Windows 0.5.0. Values are estimates in USD.
struct ModelPricing {
    var text: Double?
    var audio: Double?
    var cachedText: Double?
    var output: Double?
    var minute: Double?
    var approximateMinute = true
    var audioOnly = false
    var note: String?

    private static let gemini: [String: ModelPricing] = [
        "gemini-transcribe-1": .init(audio: 1.25, output: 7.5, minute: 0.0032, audioOnly: true),
        "gemini-3.5-transcribe-live": .init(audio: 3.5, output: 21, minute: 0.009, audioOnly: true),
        "gemini-2.0-flash": .init(text: 0.1, audio: 0.7, cachedText: 0.025, output: 0.4),
        "gemini-2.0-flash-lite": .init(text: 0.075, audio: 0.075, cachedText: 0.01875, output: 0.3),
        "gemini-2.5-pro": .init(text: 1.25, audio: 1.25, cachedText: 0.125, output: 10, note: "Up to 200k context"),
        "gemini-3.5-flash": .init(text: 1.5, audio: 1.5, cachedText: 0.375, output: 9),
        "gemini-3.5-transcribe": .init(audio: 2, output: 12, minute: 0.005, audioOnly: true),
        "gemini-2.5-flash-lite": .init(text: 0.1, audio: 0.3, cachedText: 0.025, output: 0.4, minute: 0.0005),
        "gemini-3.1-flash-lite": .init(text: 0.25, audio: 0.5, cachedText: 0.0625, output: 1.5, minute: 0.001),
        "gemini-3.5-flash-lite": .init(text: 0.3, audio: 0.3, cachedText: 0.075, output: 2.5, minute: 0.0009),
        "gemini-2.5-flash": .init(text: 0.3, audio: 1, cachedText: 0.075, output: 2.5, minute: 0.002),
        "gemini-3-flash": .init(text: 0.5, audio: 1, cachedText: 0.125, output: 3, minute: 0.002),
        "gemini-3.8-flash": .init(
            text: 0.75, audio: 0.75, cachedText: 0.1875, output: 3.75, note: "Promo through December 2026"),
        "gemini-4-hydrogen": .init(
            text: 1.5, audio: 1.5, cachedText: 0.375, output: 7.5, note: "Includes thinking tokens"),
        "gemini-3.1-pro": .init(
            text: 2, audio: 2, cachedText: 0.5, output: 12, note: "Includes thinking tokens"),
        "gemini-4-neon": .init(text: 3, audio: 3, cachedText: 0.75, output: 15, note: "Includes thinking tokens"),
        "gemini-4-carbon": .init(text: 4, audio: 4, cachedText: 1, output: 20, note: "Includes thinking tokens"),
    ]
    private static let geminiAliases = [
        "gemini-transcribe-live-1": "gemini-3.5-transcribe-live",
        "gemini-3-pro": "gemini-3.1-pro",
        "gemini-3.6-flash": "gemini-3.8-flash",
        "gemini-4-argon": "gemini-4-carbon",
    ]

    private static let openai: [String: ModelPricing] = [
        "whisper-1": .init(minute: 0.006, approximateMinute: false, audioOnly: true),
        "gpt-transcribe": .init(minute: 0.0045, approximateMinute: false, audioOnly: true),
        "gpt-live-transcribe": .init(minute: 0.017, approximateMinute: false, audioOnly: true),
        "gpt-realtime-whisper": .init(minute: 0.017, approximateMinute: false, audioOnly: true),
        "gpt-4o-mini-transcribe": .init(audio: 3, output: 5, minute: 0.003, audioOnly: true),
        "gpt-4o-transcribe": .init(audio: 6, output: 10, minute: 0.006, audioOnly: true),
        "gpt-5-nano": .init(text: 0.05, cachedText: 0.005, output: 0.4),
        "gpt-4.1-nano": .init(text: 0.1, cachedText: 0.025, output: 0.4),
        "gpt-4o-mini": .init(text: 0.15, cachedText: 0.075, output: 0.6),
        "gpt-5-mini": .init(text: 0.25, cachedText: 0.025, output: 2),
        "gpt-4.1-mini": .init(text: 0.4, cachedText: 0.1, output: 1.6),
        "gpt-5": .init(text: 1.25, cachedText: 0.125, output: 10),
        "gpt-5.2": .init(text: 1.75, cachedText: 0.175, output: 14),
        "gpt-4.1": .init(text: 2, cachedText: 0.5, output: 8),
        "gpt-4o": .init(text: 2.5, cachedText: 1.25, output: 10),
        "gpt-5.4": .init(text: 2.5, cachedText: 0.25, output: 15),
    ]

    private struct RateKey: Hashable {
        let provider: String
        let model: String
    }
    private static let rates = Mutex<[RateKey: ModelPricing?]>([:])

    // Keep repeated dated aliases and unknown IDs off the regex path.
    static func lookup(_ provider: String?, _ name: String) -> ModelPricing? {
        guard let provider else { return nil }
        let model = name.trimmed.lowercased()
        let key = RateKey(provider: provider, model: model)
        if let hit = rates.withLock({ $0[key] }) { return hit }
        let price = resolve(provider, model)
        rates.withLock { cache in
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache.updateValue(price, forKey: key)
        }
        return price
    }

    private static func resolve(_ provider: String, _ model: String) -> ModelPricing? {
        switch provider {
        case "gemini":
            if let exact = gemini[geminiAliases[model] ?? model] { return exact }
            guard !["-live", "-tts", "-image", "embedding"].contains(where: model.contains) else { return nil }
            var key = model
            for _ in 0..<3 {
                let base = key.replacingOccurrences(
                    of:
                        #"-(?:(?:preview|exp)(?:-[0-9]{2,4}-[0-9]{2,4}(?:-[0-9]{2})?)?|latest|00[0-9]|[0-9]{2,4}-[0-9]{2,4}(?:-[0-9]{2})?)$"#,
                    with: "", options: .regularExpression)
                if base == key { break }
                key = base
            }
            if key.hasPrefix("gemini-4-") {
                key = key.replacingOccurrences(of: #"-(?:low|medium|high)$"#, with: "", options: .regularExpression)
            }
            return gemini[geminiAliases[key] ?? key]
        case "openai":
            if let exact = openai[model] { return exact }
            for speechModel in ["gpt-4o-mini-transcribe", "gpt-4o-transcribe"]
            where model.hasPrefix(speechModel + "-") {
                return openai[speechModel]
            }
            var key = model.replacingOccurrences(of: #"-\d{4}-\d{2}-\d{2}$"#, with: "", options: .regularExpression)
            if key.hasSuffix("-codex") { key.removeLast(6) }
            return openai[key]
        default:
            return nil
        }
    }

    var supportsAudio: Bool { audio != nil || minute != nil }

    func baseline(audioInput: Bool) -> (usd: Double, audioTokens: Int, textTokens: Int, outputTokens: Int?)? {
        if audioInput, let minute { return (minute * 60, 0, 0, nil) }
        guard let output, audioInput ? supportsAudio : !audioOnly else { return nil }
        let audioTokens = audioInput ? 90_000 : 0
        let textTokens = audioInput ? (text == nil ? 0 : 30_000) : 42_000
        let outputTokens = 12_000
        let usd =
            (Double(audioTokens) * (audio ?? 0) + Double(textTokens) * (text ?? 0)
                + Double(outputTokens) * output) / 1_000_000
        return (usd, audioTokens, textTokens, outputTokens)
    }

    static func usd(_ value: Double) -> String {
        if value > 0 && value < 0.0001 { return "<$0.0001" }
        return currency(value, digits: value == 0 || value >= 1 ? 2 : value >= 0.01 ? 3 : 4)
    }

    private static func currency(_ value: Double, digits: Int) -> String {
        "$" + value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US")))
    }

    func hint(audioInput: Bool) -> String {
        func rawRate(_ value: Double) -> String {
            "$" + value.formatted(.number.precision(.fractionLength(2...5)).locale(Locale(identifier: "en_US")))
        }
        let minuteHint = minute.map { value in
            let formatted = value.formatted(
                .number.precision(.fractionLength(3...4)).locale(Locale(identifier: "en_US")))
            return (approximateMinute ? "~$" : "$") + formatted + "/min"
        }
        guard let output else { return minuteHint ?? "" }
        let rate = (audioInput && supportsAudio) || audioOnly ? audio : text
        var parts = [String]()
        if let rate {
            let unit =
                audioOnly || (audioInput && supportsAudio && audio != text)
                ? "%@/1M audio in"
                : audioInput && supportsAudio ? "%@/1M in" : "%@/1M text in"
            parts.append(String(format: unit.localized, rawRate(rate)))
            if audioInput, let audio, let text, audio != text {
                parts.append(String(format: "%@/1M text in".localized, rawRate(text)))
            }
        }
        if let cachedText {
            parts.append(String(format: "%@/1M cached text in".localized, rawRate(cachedText)))
        }
        parts.append(String(format: "%@/1M out".localized, rawRate(output)))
        let suffix =
            audioOnly && !audioInput
            ? "Audio speech recognition only".localized : note?.localized ?? (audioInput ? minuteHint : nil)
        return parts.joined(separator: " · ") + (suffix.map { " (\($0))" } ?? "")
    }

    func estimate(_ usage: Usage) -> Double? {
        if usage.isAudio && !supportsAudio { return nil }
        if usage.stage == .postprocess && audioOnly { return nil }
        if output == nil, let minute { return usage.audioSeconds > 0 ? usage.audioSeconds / 60 * minute : nil }
        guard let output, let audioRate = audio ?? text, let textRate = text ?? audio else { return nil }
        let audioIn = max(0, Double(usage.audioInputTokens))
        let textIn = max(0, Double(usage.textInputTokens))
        let cached = max(0, Double(usage.cachedInputTokens ?? 0))
        let input = usage.inputTokens > 0 ? Double(usage.inputTokens) : audioIn + textIn
        let out = max(0, Double(usage.outputTokens))
        // Preserve the reported counters in Usage even if the split cannot
        // account for them. A partial response cannot establish a token rate.
        guard input > 0 || out > 0, cached <= input, audioIn + textIn <= input,
            usage.totalTokens == 0 || Double(usage.totalTokens) == input + out
        else { return nil }
        let uncached = input - cached
        let inferAudio = audioIn == 0 && textIn == 0 && usage.isAudio && audio != nil
        let billAudio = inferAudio ? uncached : min(audioIn, uncached)
        let cachedTextIn = inferAudio ? 0 : (audioIn > 0 ? min(cached, textIn) : cached)
        let cachedAudioRate =
            cachedText.flatMap { rate in
                text.flatMap { $0 > 0 ? audioRate * (rate / $0) : nil }
            } ?? audioRate
        return
            (billAudio * audioRate + (uncached - billAudio) * textRate
            + cachedTextIn * (cachedText ?? textRate) + (cached - cachedTextIn) * cachedAudioRate + out * output)
            / 1_000_000
    }
}
