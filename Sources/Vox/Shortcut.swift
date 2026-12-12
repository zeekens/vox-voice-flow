import Carbon
import Foundation

struct Shortcut {
    static let keys: [String: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46, "space": 49, "return": 36, "tab": 48,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79,
        "f19": 80, "f20": 90,
    ]
    let name: String
    let mask: UInt32
    let code: UInt32
    init?(_ raw: String) {
        let parts = raw.lowercased().split(separator: "+").map { part -> String in
            let key = String(part).trimmed
            return ["win": "cmd", "super": "cmd", "command": "cmd", "control": "ctrl", "option": "alt"][key] ?? key
        }
        let modifiers = [("ctrl", controlKey), ("alt", optionKey), ("shift", shiftKey), ("cmd", cmdKey)].filter {
            parts.dropLast().contains($0.0)
        }
        guard let last = parts.last, let code = Self.keys[last], modifiers.count == parts.count - 1,
            !modifiers.isEmpty || last.hasPrefix("f") && last.count > 1
        else { return nil }
        name = (modifiers.map(\.0) + [last]).joined(separator: "+")
        mask = UInt32(modifiers.reduce(0) { $0 | $1.1 })
        self.code = UInt32(code)
    }
    var display: String {
        name.split(separator: "+").map {
            ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "cmd": "⌘", "space": "Space"][$0] ?? $0.uppercased()
        }.joined()
    }
}
