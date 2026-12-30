import AVFoundation
import AppKit
import XCTest

@testable import Vox

@MainActor private final class FakeRecorder: RecordingDevice {
    let url: URL
    var isRecording = false
    var currentTime: TimeInterval = 2
    func record() -> Bool {
        isRecording = true
        return true
    }
    func stop() { isRecording = false }
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { -15 }
    init(_ url: URL) throws {
        self.url = url
        let writer = try AVAudioFile(forWriting: url, settings: Audio.recordingSettings)
        let buffer = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 16000)!
        buffer.frameLength = 16000
        for i in 0..<16000 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.1) * 0.1 }
        try writer.write(from: buffer)
        writer.close()
    }
}

final class SessionTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @MainActor private func session(authorized: Bool = true) throws -> Session {
        let store = Store(root: root)
        try store.configure {
            $0.borderGlow = false
            $0.notifyOnEvents = false
            $0.transcriptionBackend = "custom"
            $0.customSttCommand = "printf 'Hej super whisper'"
        }
        let s = Session(store: store, microphone: Microphone(authorize: { authorized }, make: { try FakeRecorder($0) }))
        try s.reload()
        s.deliverText = { _, _ in
            XCTFail("Unexpected delivery")
            return .copied
        }
        return s
    }
    @MainActor func waitForPhase(_ expected: String, session: Session) async throws {
        for _ in 0..<150 {
            if session.phase == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Expected \(expected), saw \(session.phase) \(session.message)")
    }

    @MainActor func testStartStopAndNoPaste() async throws {
        let s = try session()
        _ = try await s.handle(["command": "start"])
        try await waitForPhase("Listening", session: s)
        XCTAssertThrowsError(try s.start())
        _ = try await s.handle(["command": "stop", "options": ["language": "sv", "paste": "no"]])
        try await waitForPhase("Idle", session: s)
        XCTAssertEqual(s.entry?.finalText, "Hej Superwhisper")
        XCTAssertEqual(s.entry?.language, "sv")
        XCTAssertEqual(s.config.language, "auto")
        XCTAssertNil(s.lastDelivery)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: s.store.runtime.path).count, 0)
    }
    @MainActor func testPasteChecksPermissionFocusAndClipboardBeforeSending() async throws {
        var sends = 0
        func check(access: Bool = true, focused: Bool = true, unchanged: Bool = true) async throws -> Delivery.Outcome {
            try await Delivery.paste(
                allowed: access, targetActive: { focused }, clipboardUnchanged: { unchanged }, modifiers: { [] },
                post: {
                    sends += 1
                    return true
                })
        }
        let denied = try await check(access: false)
        let switched = try await check(focused: false)
        let changed = try await check(unchanged: false)
        XCTAssertEqual(denied, .needsAccess)
        XCTAssertEqual(switched, .focusChanged)
        XCTAssertEqual(changed, .clipboardChanged)
        XCTAssertEqual(sends, 0)
        let sent = try await check()
        XCTAssertEqual(sent, .pasteSent)
        XCTAssertEqual(sends, 1)
    }

    @MainActor func testPasteRechecksFocusWhileWaitingForShortcutRelease() async throws {
        var active = true
        let outcome = try await Delivery.paste(
            allowed: true, targetActive: { active }, clipboardUnchanged: { true },
            modifiers: {
                active = false
                return .maskCommand
            },
            post: {
                XCTFail("Must not paste after changing apps")
                return true
            })
        XCTAssertEqual(outcome, .focusChanged)
    }

    @MainActor func testMissingPastePermissionLeavesTranscriptAndExplainsFallback() async throws {
        let s = try session()
        s.deliverText = { _, _ in .needsAccess }
        try s.start()
        try await waitForPhase("Listening", session: s)
        try s.stop()
        try await waitForPhase("Idle", session: s)
        XCTAssertEqual(s.entry?.finalText, "Hej Superwhisper")
        XCTAssertEqual(s.message, Delivery.Outcome.needsAccess.message)
        let status = try await s.handle(["command": "status"])
        XCTAssertEqual(status["lastDelivery"] as? String, "needsAccess")
        XCTAssertNil(status["finalText"])
    }

    @MainActor func testSameShortcutCanHoldOrToggleThroughDelivery() async throws {
        let s = try session()
        defer { s.cancel() }
        var delivered = [String]()
        s.deliverText = { text, _ in
            delivered.append(text)
            return .pasteSent
        }
        var press = ShortcutPress()
        func send(_ down: Bool) {
            let combo = s.config.dictationShortcuts[2]
            if let action = press.handle(combo, down: down) { s.shortcut(combo, action) }
        }
        s.config.toggleHotkeyMode = .hold
        send(true)
        try await waitForPhase("Listening", session: s)
        send(false)
        try await waitForPhase("Idle", session: s)
        XCTAssertEqual(delivered, ["Hej Superwhisper"])

        s.config.toggleHotkeyMode = .toggle
        send(true)
        send(false)
        try await waitForPhase("Listening", session: s)
        send(true)
        send(false)
        try await waitForPhase("Idle", session: s)
        XCTAssertEqual(delivered, ["Hej Superwhisper", "Hej Superwhisper"])
    }

    @MainActor func testHoldReleaseDuringContinuousSpeech() async throws {
        let s = try session()
        var delivered = [String]()
        s.deliverText = { text, _ in
            delivered.append(text)
            return .copied
        }
        defer { s.cancel() }
        s.hold(true)
        try await waitForPhase("Listening", session: s)
        // The old release exception was based on wall time, independent of
        // the recorder's duration. Keep the fake meter loud through that window.
        try await Task.sleep(for: .seconds(9))
        XCTAssertGreaterThan(s.voice.level, 0.5)
        s.hold(false)
        XCTAssertEqual(s.phase, "Transcribing")
        try await waitForPhase("Idle", session: s)
        XCTAssertEqual(delivered, ["Hej Superwhisper"])
        XCTAssertEqual(s.ledger.history.count, 1)
    }

    @MainActor func testFailedSettingsWriteKeepsOriginalAndAllowsRetry() throws {
        let s = try session()
        let original = s.config
        var edited = original
        edited.modes[0].name = "Edited mode"
        let url = root.appending(path: "config.json")
        let bytes = try Data(contentsOf: url)
        try Data("invalid".utf8).write(to: url)
        XCTAssertFalse(s.saveConfig(edited))
        XCTAssertTrue(s.isError)
        XCTAssertEqual(s.config, original)
        XCTAssertEqual(try Data(contentsOf: url), Data("invalid".utf8))
        try bytes.write(to: url)
        XCTAssertTrue(s.saveConfig(edited))
        XCTAssertFalse(s.isError)
        XCTAssertTrue(s.message.isEmpty)
        XCTAssertEqual(s.config, edited)
        XCTAssertEqual(try s.store.config(), edited)
        s.report("Microphone disconnected.", error: true)
        XCTAssertTrue(s.saveConfig(original))
        XCTAssertEqual(s.message, "Microphone disconnected.")
    }

    @MainActor func testCLIToggleDuringTranscriptionCancelsWithoutDelivering() async throws {
        let s = try session()
        _ = try await s.handle(["command": "start"])
        _ = try await s.handle(["command": "stop"])
        XCTAssertEqual(s.phase, "Transcribing")
        let response = try await s.handle(["command": "toggle"])
        XCTAssertEqual(response.string("phase"), "Idle")
        XCTAssertEqual(s.message, "Cancelled")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(s.lastDelivery)
        XCTAssertTrue(try s.store.ledger().history.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: s.store.runtime.path).isEmpty)
    }

    @MainActor func testPreferencesMergeBeforeCLIReload() throws {
        let s = try session()
        var changes = 0
        s.onConfig = { changes += 1 }
        try s.store.configure {
            try $0.set("language", "sv")
            try $0.set("ptt-key", "f14")
            $0.glowIntensity = 0.62
        }
        // The GUI is still showing its previous snapshot.
        XCTAssertEqual(s.config.language, "auto")
        s.config.autoPaste = false
        XCTAssertFalse(s.config.autoPaste)
        XCTAssertEqual(s.config.language, "sv")
        XCTAssertEqual(s.config.pttKey, "f14")
        XCTAssertEqual(s.config.glowIntensity, 0.62)
        XCTAssertEqual(try s.store.config(), s.config)
        XCTAssertEqual(changes, 1)
        try s.store.configure { $0.language = "en" }
        s.config.vocabularyTerms.append("Åre")
        XCTAssertEqual(s.config.language, "en")
        XCTAssertEqual(s.config.vocabularyTerms.last, "Åre")
        try s.reload()
        XCTAssertEqual(try s.store.config(), s.config)
        XCTAssertEqual(changes, 1)
    }

    @MainActor func testHistorySelectionFollowsVisibleMatches() throws {
        let s = try session()
        func row(_ raw: String, _ final: String) -> Entry {
            Entry(
                modeId: "clean", modeName: "Clean", language: "en", transcriptionBackend: "apple",
                postProcessBackend: "none", rawText: raw, finalText: final)
        }
        let first = row("one", "Visible A")
        let hidden = row("unrelated", "hidden")
        let last = row("Visible B", "two")
        s.updateLedger { $0.history = [first, hidden, last] }
        s.selected = hidden.id
        s.historyQuery = "visible"
        XCTAssertEqual(s.visibleHistory, [first, last])
        XCTAssertEqual(s.entry, first)
        s.moveSelection(by: 1)
        XCTAssertEqual(s.entry, last)
        s.moveSelection(by: 1)
        XCTAssertEqual(s.entry, last)
        s.moveSelection(by: -1)
        XCTAssertEqual(s.entry, first)
        s.updateLedger { $0.history.removeFirst() }
        XCTAssertEqual(s.entry, last)
        s.historyQuery = "no matches"
        s.moveSelection(by: -1)
        XCTAssertNil(s.selected)
        XCTAssertNil(s.entry)
        try s.reload()
        XCTAssertNil(s.entry)
        s.historyQuery = ""
        XCTAssertEqual(s.entry, hidden)
    }
    @MainActor func testCancelDuringTailAndRestart() async throws {
        let s = try session()
        s.hold(true)
        try await waitForPhase("Listening", session: s)
        s.hold(false)
        s.cancel()
        try s.start()
        try await waitForPhase("Listening", session: s)
        try await Task.sleep(for: .milliseconds(270))
        XCTAssertTrue(s.listening)
        XCTAssertTrue(s.ledger.history.isEmpty)
        s.cancel()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: s.store.runtime.path).isEmpty)
    }
    @MainActor func testCancelDuringDelivery() async throws {
        let s = try session()
        var delivered = false
        s.deliverText = { text, _ in
            XCTAssertEqual(text, "Hej Superwhisper")
            try await Task.sleep(for: .milliseconds(200))
            delivered = true
            return .pasteSent
        }
        try s.start()
        try await waitForPhase("Listening", session: s)
        try s.stop()
        for _ in 0..<100 {
            if s.entry != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertNotNil(s.entry)
        s.cancel()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(delivered)
        XCTAssertEqual(s.phase, "Idle")
        XCTAssertEqual(s.message, "Cancelled")
    }
    @MainActor func testCancelDuringAuthorizationCannotStartLateRecording() async throws {
        var pending: CheckedContinuation<Bool, Never>?
        let microphone = Microphone(
            authorize: { await withCheckedContinuation { pending = $0 } },
            make: { _ in
                XCTFail("Cancelled permission request started a recorder")
                throw VoxError("Unexpected capture")
            })
        let s = Session(store: Store(root: root), microphone: microphone)
        try s.start()
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let response = try XCTUnwrap(pending)
        s.cancel()
        response.resume(returning: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(s.active)
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.store.runtime.path))
    }

    @MainActor func testMenuBarColorRefreshesPersistsAndResets() throws {
        let s = try session()
        XCTAssertNil(s.config.menuBarColor)
        var updates = 0
        s.onMenuBarChanged = { updates += 1 }
        let tint = try XCTUnwrap(MenuBarColor(NSColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 0.4)))
        XCTAssertEqual(tint.red, 51)
        XCTAssertEqual(tint.green, 153)
        XCTAssertEqual(tint.blue, 255)
        XCTAssertEqual(tint.color.alphaComponent, 1)
        s.config.menuBarColor = tint
        XCTAssertEqual(updates, 1)
        s.config.showsMenuBarIcon = false
        s.config.showsMenuBarIcon = true
        XCTAssertEqual(try s.store.config().menuBarColor, tint)
        for symbol in ["waveform", "record.circle.fill", "ellipsis.circle"] {
            let icon = try XCTUnwrap(MenuBarColor.icon(symbol, label: "Vox", color: tint))
            XCTAssertEqual(icon.accessibilityDescription, "Vox")
            XCTAssertFalse(icon.isTemplate)
            // Sample in the same color space as the picker. TIFF can round-trip via device RGB.
            let context = try XCTUnwrap(
                CGContext(
                    data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: CGRect(x: 0, y: 0, width: 64, height: 64))
            NSGraphicsContext.restoreGraphicsState()
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let i = try XCTUnwrap(stride(from: 0, to: 64 * 64 * 4, by: 4).first { pixels[$0 + 3] == 255 })
            XCTAssertEqual(Int(pixels[i]), 51, accuracy: 2)
            XCTAssertEqual(Int(pixels[i + 1]), 153, accuracy: 2)
            XCTAssertEqual(Int(pixels[i + 2]), 255, accuracy: 2)
            XCTAssertTrue(try XCTUnwrap(MenuBarColor.icon(symbol, label: "Vox", color: nil)).isTemplate)
        }
        s.config.menuBarColor = nil
        XCTAssertEqual(updates, 4)
        XCTAssertNil(try s.store.config().menuBarColor)
    }

    @MainActor func testDeniedMic() async throws {
        let s = try session(authorized: false)
        try s.start()
        try await waitForPhase("Idle", session: s)
        XCTAssertTrue(s.isError)
        XCTAssertTrue(s.ledger.history.isEmpty)
    }
    @MainActor func testShortModifierChordDoesNotRecord() async throws {
        let s = try session()
        s.hold(true)
        s.cancelHold()
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(s.active)
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.store.runtime.path))
    }
    func testInstalledSpeechModels() async throws {
        guard let directory = ProcessInfo.processInfo.environment["VOX_TEST_SPEECH"] else {
            throw XCTSkip("Set VOX_TEST_SPEECH to a folder containing en.wav and sv.wav.")
        }
        for language in ["en", "sv"] {
            let url = URL(filePath: directory).appending(path: language + ".wav")
            let warm = LocalSpeech.warm(Config())
            let models = await warm.value
            XCTAssertEqual(models.locales.count, 2)
            XCTAssertEqual(models.prepared.count, 2)
            let start = ContinuousClock.now
            let candidate = try await LocalSpeech.recognize(url, config: Config(), warmup: warm)
            print(
                "Prepared local recognition", language, start.duration(to: .now), candidate.language,
                candidate.confidence)
            XCTAssertTrue(candidate.language.hasPrefix(language))
            XCTAssertGreaterThan(candidate.text.count, 10)
        }
    }
}
