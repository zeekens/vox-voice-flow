import AppKit
import Metal
import XCTest

@testable import Vox

final class StormTests: XCTestCase {
    let width = 1280, height = 800

    private func render(_ renderer: StormRenderer, _ parameters: StormFrame) throws -> [UInt8] {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let image = try XCTUnwrap(renderer.device.makeTexture(descriptor: desc))
        let command = try XCTUnwrap(renderer.render(parameters, into: image))
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed, command.error?.localizedDescription ?? "")
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        image.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    private func parameters(_ t: Double, phase: String = "Listening", intensity: Double = 0.76, level: Double = 0.47)
        -> StormFrame
    {
        var config = Config()
        config.glowInset = 9
        config.glowIntensity = intensity
        return StormFrame(
            size: CGSize(width: width, height: height), hud: CGRect(x: width / 2 - 126, y: 29, width: 252, height: 41),
            config: config, phase: phase, time: t, turns: t * config.glowOrbitSpeed * 0.62, level: level, charge: 1)
    }

    func testStorm() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal display device.") }
        let renderer = try StormRenderer(device: device)
        let pixels = try render(renderer, parameters(1.2))
        var invalid = 0
        var interior = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[offset + 3]
            let x = offset / 4 % width
            let y = offset / 4 / width
            if max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > alpha { invalid += 1 }
            if x > 120 && x < width - 120 && y > 180 && y < height - 120 && alpha > 0 { interior += 1 }
        }
        XCTAssertEqual(invalid, 0)
        XCTAssertEqual(interior, 0)
        for side in 0..<4 {
            let hits = (0..<600).filter { i in
                (0..<55).contains { j in
                    let x = side < 2 ? i + 280 : (side == 2 ? j : width - 1 - j)
                    let y = side < 2 ? (side == 0 ? j : height - 1 - j) : 100 + i
                    return pixels[(x + y * width) * 4 + 3] > 170
                }
            }
            XCTAssertGreaterThan(hits.count, 260)
        }
        let quiet = try render(renderer, parameters(1.2, level: 0))
        let loud = try render(renderer, parameters(1.2, level: 1))
        let dim = try render(renderer, parameters(1.2, intensity: 0.1))
        func brightness(_ image: [UInt8]) -> Int {
            stride(from: 0, to: image.count, by: 16).reduce(0) { $0 + Int(image[$1 + 3]) }
        }
        XCTAssertGreaterThan(brightness(quiet), 0)
        XCTAssertGreaterThan(brightness(loud), brightness(quiet) * 2)
        XCTAssertGreaterThan(brightness(pixels), brightness(dim) * 2)
        XCTAssertNotEqual(pixels, try render(renderer, parameters(2.4)))
        XCTAssertNotEqual(pixels, try render(renderer, parameters(1.2, phase: "Transcribing")))
    }

    func testVoiceGateAndAttackDecay() {
        XCTAssertEqual(VoiceLevel.response(to: -60), 0)
        XCTAssertEqual(VoiceLevel.response(to: -44.5), 0)
        XCTAssertEqual(VoiceLevel.response(to: -32.25), 0.5)
        XCTAssertEqual(VoiceLevel.response(to: -20), 1)
        XCTAssertEqual(VoiceLevel.response(to: -.infinity), 0)
        let attacked = VoiceLevel.follow(0, target: 1, seconds: 0.05)
        let decayed = VoiceLevel.follow(1, target: 0, seconds: 0.05)
        XCTAssertGreaterThan(attacked, 0.65)
        XCTAssertGreaterThan(decayed, 1 - attacked)
    }

    @MainActor func testMarginsPreserveLegacyGeometryAndRoundTripIndependently() throws {
        let screen = CGRect(x: -1440, y: -70, width: 1440, height: 900)
        var old = Config()
        old.glowInset = 23
        let encoded = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("glowTopMargin"))
        var config = try JSONDecoder().decode(Config.self, from: encoded)
        XCTAssertEqual(Glow.overlayFrame(on: screen, config: config), screen)
        try config.set("glow-top-margin", "32")
        var frame = Glow.overlayFrame(on: screen, config: config)
        XCTAssertEqual(frame.minY, screen.minY)
        XCTAssertEqual(frame.maxY, screen.maxY - 32)
        try config.set("glow-bottom-margin", "80")
        config = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        frame = Glow.overlayFrame(on: screen, config: config)
        XCTAssertEqual(frame, CGRect(x: -1440, y: 10, width: 1440, height: 788))
        XCTAssertEqual(config.glowInset, 23)
        try config.set("glow-top-margin", "-40")
        try config.set("glow-bottom-margin", "999")
        XCTAssertEqual(config.glowTopMargin, 0)
        XCTAssertEqual(config.glowBottomMargin, 240)
        XCTAssertThrowsError(try config.set("glow-bottom-margin", "nan"))
        let small = CGRect(x: 0, y: 0, width: 640, height: 400)
        XCTAssertEqual(Glow.overlayFrame(on: small, config: config).height, 300)
    }

    @MainActor func testLivePanel() async throws {
        guard ProcessInfo.processInfo.environment["VOX_STORM_LIVE"] == "1" else { return }
        _ = NSApplication.shared
        let config = Config()
        let glow = Glow()
        defer { glow.hide(config, now: true) }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The Metal view attaches asynchronously. Wait for actual frames in
        // each phase rather than assuming a fixed GPU startup time.
        func waitForFrames(after previous: Double) async throws -> StormView {
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            repeat {
                try await Task.sleep(for: .milliseconds(40))
                if let view = NSApp.windows.compactMap({ panel in
                    panel.contentView?.subviews.compactMap { $0 as? StormView }.first
                }).first, reduceMotion || view.age > previous + 0.12 {
                    return view
                }
            } while ContinuousClock.now < deadline
            throw VoxError("Timed out waiting for the Metal overlay to draw.")
        }
        glow.show("Listening", detail: "Clean Dictation", config: config, preview: true)
        let view = try await waitForFrames(after: 0)
        let panel = try XCTUnwrap(view.window)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(view.layer?.isOpaque, false)
        let age = view.age
        print("Metal view", view.drawableSize, "animation seconds", age)
        glow.show("Transcribing", detail: "Clean Dictation", config: config, preview: true)
        let processingView = try await waitForFrames(after: age)
        XCTAssertTrue(processingView === view)
        if !reduceMotion {
            XCTAssertGreaterThan(age, 0.12)
            XCTAssertGreaterThan(view.age, age + 0.12)
        }
        XCTAssertTrue(view.window === panel)
        var moved = config
        moved.glowTopMargin = 36
        moved.glowBottomMargin = 75
        let full = panel.frame
        glow.show("Listening", detail: "Clean Dictation", config: moved, preview: true)
        let next = try await waitForFrames(after: view.age)
        XCTAssertTrue(next === view)
        XCTAssertEqual(panel.frame, Glow.overlayFrame(on: full, config: moved))
        XCTAssertEqual(next.bounds.size, panel.frame.size)
        XCTAssertTrue(panel.ignoresMouseEvents)
        glow.hide(config, now: true)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(view.isPaused)
    }

    @MainActor func testPreview() throws {
        guard let path = ProcessInfo.processInfo.environment["VOX_STORM_PREVIEW"] else { return }
        let renderer = try StormRenderer(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let directory = URL(filePath: path)
        try Store.prepare(directory)
        let count = Int(ProcessInfo.processInfo.environment["VOX_STORM_COUNT"] ?? "3") ?? 3
        let badge = Glow.badge("Listening", detail: "Clean Dictation", tint: .systemCyan)
        let size = badge.fittingSize
        badge.frame = CGRect(origin: .zero, size: size)
        let hud = try XCTUnwrap(badge.bitmapImageRepForCachingDisplay(in: badge.bounds))
        badge.cacheDisplay(in: badge.bounds, to: hud)
        for i in 0..<count {
            try autoreleasepool {
                let t = count > 3 ? Double(i) / 30.0 : Double(i) * 1.3 + 0.38
                let pixels = try render(
                    renderer, parameters(t, level: 0.43 + 0.32 * sin(t * 4.6) + 0.19 * sin(t * 8.1)))
                let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
                let info = CGBitmapInfo.byteOrder32Little.union(
                    .init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
                let cg = try XCTUnwrap(
                    CGImage(
                        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil,
                        shouldInterpolate: false, intent: .defaultIntent))
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                let context = NSGraphicsContext(bitmapImageRep: bitmap)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                let box = CGRect(x: 0, y: 0, width: width, height: height)
                (i == 1 && count == 3
                    ? NSColor(white: 0.95, alpha: 1) : NSColor(srgbRed: 0.047, green: 0.05, blue: 0.095, alpha: 1))
                    .setFill()
                box.fill()
                context.cgContext.draw(cg, in: box)
                hud.draw(
                    in: CGRect(
                        x: (CGFloat(width) - size.width) / 2, y: CGFloat(height) - size.height - 9, width: size.width,
                        height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false,
                    hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: directory.appending(path: String(format: "%03d.png", i)))
            }
        }
    }
}
