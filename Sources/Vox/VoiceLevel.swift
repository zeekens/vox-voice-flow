import SwiftUI

enum VoiceLevel {
    static func response(to dB: Double) -> Double {
        guard dB.isFinite else { return 0 }
        return max(0, min(1, (dB + 44.5) / 24.5))
    }

    static func follow(_ current: Double, target: Double, seconds: Double) -> Double {
        let response = target > current ? 24.0 : 10.0
        let value = current + (target - current) * (1 - exp(-seconds * response))
        return value < 0.001 ? 0 : value
    }
}

// SwiftUI observes level and elapsed independently. Meter ticks must not
// invalidate the whole session, including history, settings and pricing.
@MainActor @Observable final class VoiceMeter {
    var level = 0.0
    var elapsed = 0
    var time: String { String(format: "%d:%02d", elapsed / 60, elapsed % 60) }

    func sample(power: Float, time: TimeInterval) {
        level = VoiceLevel.follow(level, target: VoiceLevel.response(to: Double(power)), seconds: 0.05)
        if let seconds = Int(exactly: time.rounded(.down)), seconds >= 0, seconds != elapsed { elapsed = seconds }
    }
}

struct VoiceBars: View {
    let meter: VoiceMeter
    var preview: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !preview || reduceMotion)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            let level = reduceMotion ? 0 : preview ? 0.5 + 0.42 * sin(time * 5) : meter.level
            HStack(spacing: 2) {
                ForEach(0..<5) { index in
                    let weight = 1 - abs(Double(index - 2)) * 0.28
                    Capsule().frame(width: 2, height: 3 + 12 * level * weight)
                }
            }
        }
        .frame(width: 18, height: 15)
        .accessibilityHidden(true)
    }
}

struct LogoLightning: View {
    var listening: Bool
    var busy: Bool
    let meter: VoiceMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable()
            .overlay {
                if !reduceMotion && (listening || busy) {
                    TimelineView(.animation(minimumInterval: 1 / 24)) { tick in
                        let time = tick.date.timeIntervalSinceReferenceDate
                        let energy = listening ? meter.level : 0.11 + 0.09 * sin(time * 4)
                        Canvas { context, size in
                            var bolt = Path()
                            let scale = size.width
                            let start = CGPoint(x: 0.62 * scale, y: 0.16 * size.height)
                            bolt.move(to: start)
                            for index in 1...8 {
                                let step = Double(index) / 8
                                let zigzag = index.isMultiple(of: 2) ? -1.0 : 1.0
                                let shift = sin(time * 18 + Double(index) * 1.65) * energy
                                let point = CGPoint(
                                    x: scale * (0.62 - step * 0.34 + 0.12 * zigzag + 0.12 * shift),
                                    y: size.height * (0.16 + 0.69 * step))
                                bolt.addLine(to: point)
                                if energy > 0.42 && index.isMultiple(of: 3) {
                                    bolt.addLine(to: CGPoint(x: point.x + scale * 0.2 * zigzag, y: point.y + 4))
                                    bolt.move(to: point)
                                }
                            }
                            context.stroke(
                                bolt, with: .color(Color.cyan.opacity(energy * 0.6)), lineWidth: 3 + energy * 3)
                            context.stroke(bolt, with: .color(Color.white.opacity(energy)), lineWidth: 0.7 + energy)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}
