import XCTest

@testable import Vox

final class ShortcutTests: XCTestCase {
    func testDedicatedMouseTogglePersistsAndRejectsConflicts() throws {
        var config = Config()
        try config.set("toggle-hotkey", "Mouse4")
        let roundTrip = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(roundTrip.toggleHotkey, "mouse4")
        let shortcut = try XCTUnwrap(roundTrip.dictationShortcuts.last)
        var press = ShortcutPress()
        XCTAssertEqual(press.handle(shortcut, down: true), .toggle)
        XCTAssertNil(press.handle(shortcut, down: true))
        XCTAssertNil(press.handle(shortcut, down: false))
        config.pttKey2 = "mouse4"
        XCTAssertThrowsError(try config.validateShortcuts())
        XCTAssertThrowsError(try config.set("open-hotkey", "mouse4"))
    }

    func testLegacySettingsAndNewModesRoundTrip() throws {
        let old = Config()
        var data = try XCTUnwrap(try CLI.encoded(old) as? JSON)
        data["pttKey2"] = "mouse5"
        for key in ["pttKeyMode", "pttKey2Mode", "toggleHotkeyMode"] { data.removeValue(forKey: key) }
        var c = try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: data))
        XCTAssertEqual(c.dictationShortcuts.map(\.key), ["rcmd", "mouse5", "ctrl+alt+space"])
        XCTAssertEqual(c.dictationShortcuts.map(\.mode), [.hold, .hold, .toggle])
        try c.set("ptt-key-mode", "toggle")
        try c.set("ptt-key-2-mode", "toggle")
        try c.set("toggle-hotkey-mode", "hold")
        let updated = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(updated.dictationShortcuts.map(\.mode), [.toggle, .toggle, .hold])
        XCTAssertEqual(updated.openHotkey, old.openHotkey)
        XCTAssertThrowsError(try c.set("toggle-hotkey-mode", "invalid"))
    }

    func testDisabledAndDuplicateBindings() throws {
        var c = Config()
        try c.set("ptt-key", "none")
        try c.set("toggle-hotkey", "none")
        XCTAssertNoThrow(try c.validateShortcuts())
        try c.set("ptt-key-2", "f18")
        try c.set("open-hotkey", "F18")
        XCTAssertThrowsError(try c.validateShortcuts())
        try c.set("open-hotkey", "control+option+space")
        try c.set("toggle-hotkey", "alt+ctrl+space")
        XCTAssertThrowsError(try c.validateShortcuts())
    }

    func testHoldAndToggleIgnoreRepeatsAndUnmatchedReleases() {
        for key in ["mouse5", "ctrl+alt+space", "f18", "rcmd"] {
            var press = ShortcutPress()
            let hold = DictationShortcut(key: key, mode: .hold)
            let toggle = DictationShortcut(key: key, mode: .toggle)
            XCTAssertNil(press.handle(hold, down: false))
            XCTAssertEqual(press.handle(hold, down: true), .startHold)
            XCTAssertNil(press.handle(hold, down: true))
            XCTAssertNil(press.handle(DictationShortcut(key: "mouse4", mode: .hold), down: false))
            XCTAssertEqual(press.handle(hold, down: false), .endHold)
            for _ in 0..<2 {
                XCTAssertEqual(press.handle(toggle, down: true), key == "rcmd" ? nil : .toggle)
                XCTAssertNil(press.handle(toggle, down: true))
                XCTAssertEqual(press.handle(toggle, down: false), key == "rcmd" ? .toggle : nil)
                XCTAssertNil(press.handle(toggle, down: false))
            }
        }
    }

    func testCancelDisarmsPendingModifierTap() {
        for mode in [ShortcutMode.hold, .toggle] {
            var press = ShortcutPress()
            let modifier = DictationShortcut(key: "rcmd", mode: mode)
            _ = press.handle(modifier, down: true)
            XCTAssertEqual(press.reset(), mode == .hold ? .cancelHold : nil)
            XCTAssertNil(press.handle(modifier, down: false))
            XCTAssertNil(press.current)
        }
    }

    func testModifiedClickDisarmsOnlyThePendingModifierTap() {
        var press = ShortcutPress()
        let command = DictationShortcut(key: "rcmd", mode: .toggle)
        let mouse = DictationShortcut(key: "mouse5", mode: .hold)
        XCTAssertNil(press.handle(command, down: true))
        press.mouseDown()
        XCTAssertNil(press.handle(command, down: false))
        XCTAssertNil(press.handle(command, down: true))
        press.mouseDown()
        XCTAssertEqual(press.handle(mouse, down: true), .startHold)
        press.mouseDown()
        XCTAssertNil(press.handle(command, down: false))
        XCTAssertEqual(press.handle(mouse, down: false), .endHold)
        XCTAssertNil(press.handle(command, down: true))
        XCTAssertEqual(press.handle(command, down: false), .toggle)
    }

    @MainActor func testWindowShortcutsStayInMicrophoneFreeTest() async {
        let session = Session(
            microphone: Microphone(
                authorize: {
                    XCTFail("Window shortcuts must not start a recording during a test")
                    return false
                }, make: { _ in throw VoxError("Unexpected audio capture") }))
        session.testShortcuts()
        defer { session.testShortcuts(0) }
        for key in ["ctrl+r", "space"] {
            session.windowShortcut(key)
            await Task.yield()
            XCTAssertFalse(session.active)
            let shortcut = DictationShortcut(key: key, mode: .toggle)
            XCTAssertEqual(session.shortcutTest, shortcut.display + " · " + "Toggle".localized)
        }
    }

    @MainActor func testChangingModeReinstallsWithoutChangingOtherKeys() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = Session(store: Store(root: root))
        var changes = 0
        session.onConfig = { changes += 1 }
        session.config.pttKeyMode = .toggle
        XCTAssertEqual(changes, 1)
        try session.store.configure { try $0.set("toggle-hotkey-mode", "hold") }
        try session.reload()
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(session.config.dictationShortcuts.map(\.mode), [.toggle, .hold, .hold])
        session.config.language = "sv"
        XCTAssertEqual(changes, 2)
    }

    @MainActor func testShortcutCheckDoesNotRecordAndExpires() async throws {
        let session = Session(
            microphone: Microphone(
                authorize: {
                    XCTFail("Testing must not request the microphone")
                    return false
                }, make: { _ in throw VoxError("Unexpected audio capture") }))
        let binding = DictationShortcut(key: "mouse5", mode: .hold)
        var resets = 0
        session.resetShortcutPress = { resets += 1 }
        session.testShortcuts(100)
        session.shortcut(binding, .startHold)
        XCTAssertTrue(session.shortcutTest?.contains(binding.display) == true)
        session.shortcut(binding, .endHold)
        session.shortcut(.init(key: "ctrl+alt+space", mode: .toggle), .toggle)
        XCTAssertFalse(session.active)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(session.shortcutTest)
        XCTAssertEqual(resets, 1)
    }
}
