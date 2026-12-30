import AVFoundation
import Accelerate
import FoundationModels
import Speech

enum Audio {
    static let recordingSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ]

    // Decode at most 100 ms at a time. Stop scanning once a voiced window is found.
    static func inspect(_ url: URL) throws -> Double {
        guard (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 > 0 else { throw VoxError.silent }
        let audio: AVAudioFile
        do { audio = try AVAudioFile(forReading: url) } catch {
            if ["ogg", "opus", "webm"].contains(url.pathExtension.lowercased()) { return 0 }
            throw VoxError("Could not decode the audio file.")
        }
        let format = audio.processingFormat
        let capacity = AVAudioFrameCount(format.sampleRate / 10)
        guard audio.length > 0, capacity > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw VoxError.silent }
        while audio.framePosition < audio.length {
            try Task.checkCancellation()
            try audio.read(into: buffer, frameCount: capacity)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(format.channelCount) {
                var rms: Float = 0
                vDSP_rmsqv(channels[channel], 1, &rms, vDSP_Length(buffer.frameLength))
                if rms * 32768 >= 85 { return Double(audio.length) / format.sampleRate }
            }
        }
        throw VoxError.silent
    }

    // Encode longer PCM clips using Core Audio. No subprocess, decoded audio stays bounded.
    static func compact(_ file: URL, in dir: URL, provider: String) throws -> URL {
        guard ["openai", "gemini"].contains(provider), file.pathExtension.lowercased() == "wav",
            (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 > 192_000
        else { return file }
        let input = try AVAudioFile(forReading: file)
        let format = input.processingFormat
        let openAI = provider == "openai"
        let out = dir.appending(path: openAI ? "speech.m4a" : "speech.flac")
        var settings: [String: Any] = [
            AVFormatIDKey: openAI ? kAudioFormatMPEG4AAC : kAudioFormatFLAC,
            AVNumberOfChannelsKey: format.channelCount, AVSampleRateKey: format.sampleRate,
        ]
        if openAI { settings[AVEncoderBitRateKey] = 32000 } else { settings[AVEncoderBitDepthHintKey] = 16 }
        let writer = try AVAudioFile(forWriting: out, settings: settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return file }
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try writer.write(from: buffer)
        }
        writer.close()
        return out
    }
}

enum LocalSpeech {
    struct Candidate {
        var text: String
        var confidence: Double
        var language: String
    }
    struct Prepared: Sendable {
        let locale: Locale
        let module: DictationTranscriber
        let analyzer: SpeechAnalyzer
    }
    struct WarmModels: Sendable {
        let locales: [Locale]
        let prepared: [Prepared]
    }
    typealias Warmup = Task<WarmModels, Never>

    // Prepare on-device models while recording. A failed preparation is
    // retried normally when the finalized WAV is available.
    static func warm(_ config: Config) -> Warmup {
        Task.detached(priority: .userInitiated) {
            let locales = await available(config)
            return await withTaskGroup(of: Prepared?.self) { group in
                for locale in locales {
                    group.addTask {
                        guard !Task.isCancelled, let prepared = try? await make(locale, config: config) else {
                            return nil
                        }
                        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [prepared.module])
                        do {
                            try await prepared.analyzer.prepareToAnalyze(in: format)
                            return prepared
                        } catch { return nil }
                    }
                }
                var ready = [Prepared]()
                for await model in group { if let model { ready.append(model) } }
                return WarmModels(locales: locales, prepared: ready)
            }
        }
    }

    private static func available(_ config: Config) async -> [Locale] {
        let languages = config.language == "auto" ? ["en", "sv"] : [config.language]
        let installed = await DictationTranscriber.installedLocales
        return languages.compactMap { language in
            installed.first {
                $0.identifier.replacingOccurrences(of: "-", with: "_") == (language == "en" ? "en_US" : "sv_SE")
            }
                ?? installed.first { $0.language.languageCode?.identifier == language }
        }
    }

    static func recognize(_ url: URL, config: Config, warmup: Warmup? = nil) async throws -> Candidate {
        // The recording snapshot already resolved the installed locales. Keep
        // every choice, including languages whose preparation needs a retry.
        let models = await warmup?.value
        let choices: [Locale]
        if let models, !models.locales.isEmpty {
            choices = models.locales
        } else {
            choices = await available(config)
        }
        let prepared = models?.prepared ?? []
        try Task.checkCancellation()
        guard !choices.isEmpty else {
            throw VoxError("Install a speech language in Settings → Speech, then try again.")
        }
        return try await withThrowingTaskGroup(of: Candidate.self) { group in
            for locale in choices {
                group.addTask {
                    if let warm = prepared.first(where: { $0.locale == locale }) {
                        do { return try await transcribe(url, using: warm) } catch { try Task.checkCancellation() }
                    }
                    return try await transcribe(url, using: make(locale, config: config))
                }
            }
            var best: Candidate?
            var failure: Error = VoxError.silent
            while let next = await group.nextResult() {
                switch next {
                case .success(let value):
                    if !value.text.isEmpty && value.confidence > (best?.confidence ?? -1) { best = value }
                case .failure(let error): failure = error
                }
            }
            try Task.checkCancellation()
            guard let best else { throw failure }
            return best
        }
    }

    private static func make(_ locale: Locale, config: Config) async throws -> Prepared {
        var preset = DictationTranscriber.Preset.longDictation
        preset.attributeOptions = [.transcriptionConfidence]
        if config.mode.id != "verbatim" {
            preset.transcriptionOptions.insert(.punctuation)
        } else {
            preset.transcriptionOptions.remove(.punctuation)
        }
        let module = DictationTranscriber(locale: locale, preset: preset)
        let analyzer = SpeechAnalyzer(modules: [module])
        let context = AnalysisContext()
        context.contextualStrings[.general] = Array(config.hints.prefix(100))
        try await analyzer.setContext(context)
        return Prepared(locale: locale, module: module, analyzer: analyzer)
    }

    private static func transcribe(_ file: URL, using prepared: Prepared) async throws -> Candidate {
        let module = prepared.module
        let analyzer = prepared.analyzer
        let locale = prepared.locale
        return try await withTaskCancellationHandler {
            try await analyzer.start(inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
            var transcript = ""
            var scores = [Double]()
            for try await result in module.results {
                try Task.checkCancellation()
                let text = result.text
                transcript += String(text.characters)
                scores += text.runs.compactMap { $0.transcriptionConfidence }
            }
            try Task.checkCancellation()
            return Candidate(
                text: transcript.trimmed, confidence: scores.reduce(0, +) / Double(max(1, scores.count)),
                language: locale.identifier)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    static func install(_ code: String) async throws {
        let locale = Locale(identifier: code == "en" ? "en_US" : "sv_SE")
        let module = DictationTranscriber(locale: locale, preset: .longDictation)
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await download.downloadAndInstall()
        }
    }

    static func format(_ text: String, config: Config) async throws -> String {
        guard SystemLanguageModel.default.isAvailable else {
            throw VoxError("Apple Intelligence is unavailable on this Mac. Choose another post-processor in Settings.")
        }
        let session = LanguageModelSession(instructions: "Rewrite dictation as requested. Return the final text only.")
        return try await session.respond(to: config.prompt(text: text)).content
    }
}

@MainActor protocol RecordingDevice: AnyObject {
    var url: URL { get }
    var isRecording: Bool { get }
    var currentTime: TimeInterval { get }
    func record() -> Bool
    func stop()
    func updateMeters()
    func averagePower(forChannel channelNumber: Int) -> Float
}
extension AVAudioRecorder: RecordingDevice {}

struct Microphone {
    var authorize: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    var make: @MainActor (URL) throws -> RecordingDevice = { url in
        let recorder = try AVAudioRecorder(url: url, settings: Audio.recordingSettings)
        recorder.isMeteringEnabled = true
        return recorder
    }
}
