import Foundation

struct ModelLatency {
    enum Tier { case fast, medium, slow }
    let tier: Tier
    let label: String
    let detail: String
    var medianMs: Int? = nil

    static func estimate(backend: String, model: String, audio: Bool, events: [Usage]) -> Self {
        let name = model.trimmed.lowercased()
        let samples =
            name.isEmpty
            ? []
            : events.compactMap { event -> Int? in
                guard event.backend == backend, event.model.trimmed.lowercased() == name,
                    event.isAudio == audio, let ms = event.latencyMs, ms > 0
                else { return nil }
                return ms
            }.sorted()
        if samples.count >= 3 {
            let middle = samples.count / 2
            let ms =
                samples.count.isMultiple(of: 2)
                ? samples[middle - 1] + (samples[middle] - samples[middle - 1]) / 2
                : samples[middle]
            let text =
                ms < 1000
                ? "≈\(ms) ms"
                : "≈" + (Double(ms) / 1000).formatted(.number.precision(.fractionLength(ms < 10_000 ? 1 : 0))) + " s"
            let detail = String(format: "Observed median across %lld calls.".localized, Int64(samples.count))
            return Self(
                tier: ms < 2000 ? .fast : ms < 4000 ? .medium : .slow, label: text, detail: detail, medianMs: ms)
        }
        let (tier, range) = baseline(backend: backend, name: name, audio: audio)
        return Self(
            tier: tier, label: "≈\(range) s",
            detail: "Baseline for about two sentences (7 seconds of speech). Updates after three timed calls.".localized
        )
    }

    private static func baseline(backend: String, name: String, audio: Bool) -> (Tier, String) {
        switch backend {
        case "apple", "superwhisper", "custom": return (.fast, "0.5–1.5")
        case "agy":
            if name.contains("flash") { return (.medium, "2.0–3.5") }
            if name.contains("hydrogen-low") { return (.medium, "2.5–4.5") }
            return (.slow, ["neon", "carbon", "argon"].contains(where: name.contains) ? "5–9" : "3.5–6")
        case "codex":
            return ["mini", "nano"].contains(where: name.contains) ? (.medium, "2.0–3.8") : (.slow, "3.0–6")
        case "openai":
            if !audio {
                return ["mini", "nano"].contains(where: name.contains) ? (.fast, "0.5–1.2") : (.medium, "1.5–3.2")
            }
            if ["live", "realtime"].contains(where: name.contains) { return (.fast, "0.5–1.0") }
            if name.hasPrefix("gpt-4o-mini-transcribe") { return (.fast, "0.8–1.4") }
            if name.hasPrefix("gpt-transcribe") { return (.fast, "0.9–1.5") }
            if name.hasPrefix("gpt-4o-transcribe") { return (.fast, "1.1–1.8") }
            return (.fast, name == "whisper-1" ? "1.2–2.0" : "1.0–2.0")
        default:
            if name.contains("transcribe") { return (.fast, "0.9–1.6") }
            if name.contains("flash-lite") { return (.fast, audio ? "0.8–1.5" : "0.5–1.0") }
            if ["gemini-2.0-flash", "gemini-2.5-flash", "gemini-3-flash"].contains(where: name.hasPrefix) {
                return (.fast, audio ? "1.1–2.0" : "0.7–1.4")
            }
            if ["gemini-3.5-flash", "gemini-3.6-flash", "gemini-3.8-flash"].contains(where: name.hasPrefix) {
                return (.medium, audio ? "1.6–2.8" : "1.1–2.1")
            }
            if name.contains("hydrogen") { return (.medium, audio ? "2.0–3.8" : "1.5–2.8") }
            if name.contains("-pro") { return (.medium, audio ? "2.5–4.5" : "1.8–3.5") }
            if name.contains("neon") { return (.slow, audio ? "3.5–6.5" : "2.8–5.0") }
            if ["carbon", "argon"].contains(where: name.contains) { return (.slow, audio ? "5–9" : "4–7") }
            return (.medium, audio ? "1.5–3.0" : "1.0–2.2")
        }
    }
}
