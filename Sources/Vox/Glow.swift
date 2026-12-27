import AppKit
import MetalKit
import SwiftUI

@MainActor final class Glow {
    private var window: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var load: Task<StormRenderer?, Never>?
    private var attachment: Task<Void, Never>?
    private var storm: StormView?
    private var phase = ""
    private let microphone = VoiceMeter()

    // Compile away from the microphone and the main thread. The cached pipeline
    // uses no drawables and schedules no frames while the panel is hidden.
    func prepare() {
        guard load == nil else { return }
        load = Task.detached(priority: .userInitiated) {
            guard let device = MTLCreateSystemDefaultDevice() else { return nil }
            do { return try StormRenderer(device: device) } catch {
                NSLog("Vox storm renderer: %@", error.localizedDescription)
                return nil
            }
        }
    }

    func setLevel(_ input: Double) {
        microphone.level = input
        storm?.meter = input
    }

    // Reserve empty strips outside the panel, including the halo and status badge.
    // AppKit measures y from the bottom. Keep the two limits independent on short displays.
    static func overlayFrame(on screen: CGRect, config: Config) -> CGRect {
        let limit = min(Config.glowMarginRange.upperBound, max(0, floor((screen.height - 200) / 2)))
        let top = min(limit, max(0, config.glowTopMargin ?? 0))
        let bottom = min(limit, max(0, config.glowBottomMargin ?? 0))
        return CGRect(
            x: screen.minX, y: screen.minY + bottom, width: screen.width, height: screen.height - top - bottom)
    }

    func show(_ title: String, detail: String, config c: Config, timeout: Int = 0, preview: Bool = false) {
        hideTask?.cancel()
        attachment?.cancel()
        prepare()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else {
            return
        }
        let frame = Self.overlayFrame(on: screen.frame, config: c)
        let panel =
            window
            ?? NSPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false)
        window = panel
        panel.setFrame(frame, display: false)
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        if phase != title { setLevel(0) }
        let tint: NSColor =
            switch title {
            case "Completed": .systemMint
            case "Error": .systemRed
            case "Listening": .systemCyan
            default: .systemPurple
            }
        let root = NSView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        let hud = Self.badge(title, detail: detail, tint: tint, meter: microphone, preview: preview)
        let size = hud.fittingSize
        let width = min(size.width, root.bounds.width - 80, 620)
        let reserved = screen.frame.maxY - frame.maxY
        let top = max(screen.safeAreaInsets.top - reserved, c.glowInset)
        hud.frame = NSRect(
            x: (root.bounds.width - width) / 2, y: root.bounds.height - size.height - top, width: width,
            height: size.height)
        let pill = CGRect(x: hud.frame.minX, y: top, width: width, height: size.height).insetBy(dx: 20, dy: 20)
        root.addSubview(hud)
        panel.contentView = root
        phase = title
        panel.orderFrontRegardless()

        attachment = Task {
            let renderer = await load?.value
            guard !Task.isCancelled, panel.contentView === root else { return }
            if let renderer {
                let view: StormView
                if let storm {
                    view = storm
                    view.resize(to: root.bounds, scale: screen.backingScaleFactor)
                    view.update(config: c, phase: title, hud: pill)
                } else {
                    view = StormView(
                        bounds: root.bounds, renderer: renderer, scale: screen.backingScaleFactor, config: c,
                        phase: title, hud: pill)
                    storm = view
                }
                view.simulateVoice = preview
                view.meter = microphone.level
                root.addSubview(view, positioned: .below, relativeTo: hud)
                view.needsDisplay = true
            } else {
                // Some remote desktops do not expose a Metal device.
                let rim = CAShapeLayer()
                rim.frame = root.bounds
                rim.path = CGPath(
                    roundedRect: root.bounds.insetBy(dx: c.glowInset, dy: c.glowInset), cornerWidth: c.glowCornerRadius,
                    cornerHeight: c.glowCornerRadius, transform: nil)
                rim.strokeColor = tint.cgColor
                rim.fillColor = nil
                rim.lineWidth = 6 * c.glowBorderScale
                rim.opacity = Float(c.glowIntensity)
                rim.shadowRadius = 9
                rim.shadowColor = tint.cgColor
                rim.shadowOpacity = 1
                root.layer?.insertSublayer(rim, at: 0)
            }
        }
        if timeout > 0 {
            hideTask = Task {
                do { try await Task.sleep(for: .milliseconds(timeout)) } catch { return }
                hide(c)
            }
        }
    }

    static func badge(
        _ title: String, detail: String, tint: NSColor, meter: VoiceMeter? = nil, preview: Bool = false
    ) -> NSView {
        NSHostingView(
            rootView: HStack(spacing: 10) {
                if title == "Listening" {
                    VoiceBars(meter: meter ?? VoiceMeter(), preview: preview)
                        .foregroundStyle(Color(nsColor: tint))
                } else {
                    Image(
                        systemName: title == "Error"
                            ? "exclamationmark.triangle.fill"
                            : title == "Completed" ? "checkmark.circle.fill" : "waveform"
                    ).foregroundStyle(Color(nsColor: tint))
                }
                Text(title.localized).bold()
                if !detail.isEmpty { Text(detail.localized).foregroundStyle(.secondary).lineLimit(2) }
            }.font(.system(size: 14)).padding(.horizontal, 18).padding(.vertical, 12)
                .background(Color(red: 0.035, green: 0.03, blue: 0.095).opacity(0.96), in: Capsule())
                .overlay(
                    Capsule().stroke(
                        LinearGradient(
                            colors: [.purple, Color(nsColor: tint), .indigo], startPoint: .leading, endPoint: .trailing),
                        lineWidth: 1.2)
                )
                .shadow(color: Color(nsColor: tint).opacity(0.5), radius: 12).padding(20).environment(
                    \.colorScheme, .dark))
    }

    func hide(_ c: Config, now: Bool = false) {
        hideTask?.cancel()
        attachment?.cancel()
        attachment = nil
        phase = ""
        setLevel(0)
        guard let panel = window else { return }
        if now || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            close(panel)
            return
        }
        let ms = Int(c.glowFadeMs)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Double(ms) / 1000
            panel.contentView?.animator().alphaValue = 0
        }
        hideTask = Task {
            do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
            if phase.isEmpty { close(panel) }
        }
    }

    private func close(_ panel: NSPanel) {
        storm?.isPaused = true
        storm = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
