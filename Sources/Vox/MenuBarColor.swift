import SwiftUI

// A missing color keeps the system template, which adapts to the menu bar background.
struct MenuBarColor: Codable, Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        red = UInt8(clamping: Int((rgb.redComponent * 255).rounded()))
        green = UInt8(clamping: Int((rgb.greenComponent * 255).rounded()))
        blue = UInt8(clamping: Int((rgb.blueComponent * 255).rounded()))
    }

    var color: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    static func icon(_ symbol: String, label: String, color: Self?) -> NSImage? {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) else { return nil }
        guard let color else { return image }
        // Render at the display scale and keep AppKit from recoloring the symbol as a template.
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.color.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        tinted.accessibilityDescription = label
        return tinted
    }
}

struct MenuBarColorSetting: View {
    @Binding var selection: MenuBarColor?

    var body: some View {
        LabeledContent("Menu bar icon color") {
            Image(systemName: "waveform").foregroundStyle(Color(nsColor: selection?.color ?? .labelColor))
                .accessibilityHidden(true)
            ColorPicker(
                "Menu bar icon color",
                selection: Binding(
                    get: { Color(nsColor: selection?.color ?? .labelColor) },
                    set: { selection = MenuBarColor(NSColor($0)) }
                ), supportsOpacity: false
            ).labelsHidden()
            Button("Use system color") { selection = nil }.disabled(selection == nil)
        }
    }
}
