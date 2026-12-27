import MetalKit
import QuartzCore

struct StormFrame {
    let screen: SIMD4<Float>
    let border: SIMD4<Float>
    let badge: SIMD4<Float>
    let state: SIMD4<Float>

    init(
        size: CGSize, hud: CGRect, config: Config, phase: String, time: Double, turns: Double, level: Double,
        charge: Double
    ) {
        let settle = phase == "Completed"
        let busy = phase != "Listening" && phase != "Error" && !settle
        screen = SIMD4(Float(size.width), Float(size.height), Float(time), Float(min(1, max(0, level))))
        let thickness = 1 + (config.glowBorderScale - 0.6) * 1.05
        border = SIMD4(
            Float(config.glowInset), Float(config.glowCornerRadius), Float(thickness), Float(config.glowIntensity))
        badge = SIMD4(
            Float(hud.width / 2), Float(hud.midY), Float(hud.height / 2),
            Float(turns.truncatingRemainder(dividingBy: 1)))
        state = SIMD4(busy ? 1 : 0, settle ? 1 : 0, phase == "Error" ? 1 : 0, Float(charge))
    }
}

final class StormRenderer: Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw VoxError("Metal queue unavailable.") }
        self.queue = queue
        let library = try device.makeLibrary(source: StormShader.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "stormVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "stormFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    @discardableResult
    func render(_ frame: StormFrame, into texture: MTLTexture, present drawable: CAMetalDrawable? = nil)
        -> MTLCommandBuffer?
    {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.loadAction = .clear
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        color.storeAction = .store
        guard let command = queue.makeCommandBuffer(),
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        var uniforms = frame
        var pixelSize = SIMD2(frame.screen.x / Float(texture.width), frame.screen.y / Float(texture.height))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StormFrame>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StormFrame>.stride, index: 0)
        encoder.setFragmentBytes(&pixelSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4)
        encoder.endEncoding()
        if let drawable { command.present(drawable) }
        command.commit()
        return command
    }
}

@MainActor final class StormView: MTKView {
    override var isOpaque: Bool { false }
    private let renderer: StormRenderer
    private var config: Config
    private var phase: String
    private var hud: CGRect
    private var lastTime: Double = CACurrentMediaTime()
    private(set) var age = 0.0
    private var time = 0.0
    private var turns = 0.0
    private var voice = 0.0
    var meter = 0.0
    var simulateVoice = false

    init(bounds: CGRect, renderer: StormRenderer, scale: CGFloat, config: Config, phase: String, hud: CGRect) {
        self.renderer = renderer
        self.config = config
        self.phase = phase
        self.hud = hud
        super.init(frame: bounds, device: renderer.device)
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        colorPixelFormat = .bgra8Unorm
        preferredFramesPerSecond = 30
        autoResizeDrawable = false
        resize(to: bounds, scale: scale)
        update(config: config, phase: phase, hud: hud)
    }

    func resize(to bounds: CGRect, scale: CGFloat) {
        if frame != bounds { frame = bounds }
        let factor = min(scale, sqrt(5_000_000 / (bounds.width * bounds.height)))
        let size = CGSize(width: round(bounds.width * factor), height: round(bounds.height * factor))
        if drawableSize != size { drawableSize = size }
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }

    func update(config: Config, phase: String, hud: CGRect) {
        self.config = config
        if self.phase != phase { meter = 0 }
        self.phase = phase
        self.hud = hud
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        isPaused = reduce
        enableSetNeedsDisplay = reduce
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable else { return }
        let now = CACurrentMediaTime()
        let dt = min(now - lastTime, 0.08)
        lastTime = now
        let listening = phase == "Listening"
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let sample = simulateVoice ? 0.45 + 0.33 * sin(age * 4.6) + 0.18 * sin(age * 8.1) : meter
        let target = listening && !reduce ? sample : 0
        voice = simulateVoice ? VoiceLevel.follow(voice, target: target, seconds: dt) : target
        if !reduce {
            age += dt
            time += dt * (listening ? 0.78 + voice * 0.68 : 0.54)
            turns += dt * config.glowOrbitSpeed * (listening ? 0.62 : 1)
        }
        let frame = StormFrame(
            size: bounds.size, hud: hud, config: config, phase: phase, time: time, turns: turns, level: voice,
            charge: reduce ? 1 : min(1, 0.32 + age * 4.5))
        renderer.render(frame, into: drawable.texture, present: drawable)
    }
}
