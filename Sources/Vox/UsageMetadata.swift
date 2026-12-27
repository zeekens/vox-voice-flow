import Foundation

// Provider metadata is optional. A bad counter must not crash the app or
// turn a successful transcription into a bogus metered cost.
extension Usage {
    static func reportedSeconds(_ value: Any?, fallback: Double) -> Double {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.doubleValue > 0, number.doubleValue <= Double(UInt32.max)
        else { return fallback }
        return number.doubleValue
    }

    static func tokens(_ data: JSON, backend: String, model: String, duration: Double = 0) -> Usage {
        var item = Usage(backend: backend, model: model)
        item.audioSeconds = reportedSeconds(data["seconds"], fallback: duration)
        var invalid = false
        // Only per-request fields are bounded. All-time totals stay 64-bit.
        func count(_ object: JSON, _ names: String...) -> Int? {
            for name in names {
                guard let value = object[name], !(value is NSNull) else { continue }
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let count = number as? Int, UInt32(exactly: count) != nil
                else {
                    invalid = true
                    return nil
                }
                return count
            }
            return nil
        }

        item.inputTokens =
            count(data, "input_tokens", "prompt_tokens", "promptTokenCount", "prompt_token_count", "inputTokens") ?? 0
        let output =
            count(
                data, "output_tokens", "completion_tokens", "candidatesTokenCount", "candidates_token_count",
                "outputTokens") ?? 0
        item.outputTokens = output + (count(data, "thoughtsTokenCount", "thoughts_token_count") ?? 0)
        item.totalTokens = count(data, "total_tokens", "totalTokenCount", "total_token_count", "totalTokens") ?? 0

        let details = data["input_token_details"] as? JSON ?? data.object("input_tokens_details")
        item.cachedInputTokens =
            count(details, "cached_tokens")
            ?? count(
                data, "cached_input_tokens", "cached_tokens", "cachedInputTokens", "cachedContentTokenCount",
                "cached_content_token_count") ?? 0
        // Some compatible endpoints include both spelling variants or both
        // aggregate and per-modality fields. They describe the same input.
        let parts = data["promptTokensDetails"] as? [JSON] ?? data.objects("prompt_tokens_details")
        var audio = 0
        var text = 0
        for part in parts {
            let tokens = count(part, "tokenCount", "token_count") ?? 0
            switch part.string("modality") {
            case "AUDIO": audio += tokens
            case "TEXT": text += tokens
            default: break
            }
        }
        item.audioInputTokens =
            count(details, "audio_tokens") ?? count(data, "audio_tokens", "audioInputTokens") ?? audio
        item.textInputTokens = count(details, "text_tokens") ?? count(data, "text_tokens", "textInputTokens") ?? text
        // The cached count is a subset of input, not a third modality.
        if item.inputTokens == 0 {
            item.inputTokens = max(item.audioInputTokens + item.textInputTokens, item.cachedInputTokens ?? 0)
        }
        if item.totalTokens == 0 { item.totalTokens = item.inputTokens + item.outputTokens }
        if invalid || UInt32(exactly: item.audioInputTokens) == nil || UInt32(exactly: item.textInputTokens) == nil
            || UInt32(exactly: item.inputTokens) == nil || UInt32(exactly: item.totalTokens) == nil
        {
            return Usage(backend: backend, model: model, audioSeconds: item.audioSeconds)
        }
        if backend == "codex" { item.textInputTokens = max(0, item.inputTokens - (item.cachedInputTokens ?? 0)) }
        return item
    }
}
