import SwiftUI

struct RecordingWaveform: View {
    static let size = CGSize(width: 112, height: 34)
    let level: Float

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var envelope = Envelope()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
            let strength = reduceMotion ? Double(level) : envelope.value(at: timeline.date)
            let phase = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate * 7.5
            Canvas { context, size in
                Self.draw(in: &context, size: size, strength: strength, phase: phase)
            }
        }
        .onChange(of: level, initial: true) { _, sample in
            envelope.retarget(Double(sample), at: .now)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            Capsule()
                .fill(LinearGradient(
                    colors: [Color(white: 0.16), Color(white: 0.075)],
                    startPoint: .top, endPoint: .bottom
                ))
                .strokeBorder(LinearGradient(
                    colors: [.white.opacity(0.28), .white.opacity(0.08)],
                    startPoint: .top, endPoint: .bottom
                ), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone activity")
        .accessibilityValue(Text(Double(level), format: .percent.precision(.fractionLength(0))))
    }

    private struct Envelope {
        var start = 0.0
        var target = 0.0
        var timestamp = Date.now

        func value(at date: Date) -> Double {
            let timeConstant = target > start ? 0.032 : 0.14
            let elapsed = max(0, date.timeIntervalSince(timestamp))
            return target + (start - target) * exp(-elapsed / timeConstant)
        }

        mutating func retarget(_ sample: Double, at date: Date) {
            start = value(at: date)
            target = sample
            timestamp = date
        }
    }

    private static func draw(in context: inout GraphicsContext, size: CGSize, strength: Double, phase: Double) {
        let inset = 9.0
        let width = size.width - 2 * inset
        guard width >= 1 else { return }
        let center = size.height / 2
        let amplitude = 0.6 + 12.5 * strength
        var lead = Path()
        var echo = Path()
        var undertone = Path()
        let origin = CGPoint(x: inset, y: center)
        lead.move(to: origin)
        echo.move(to: origin)
        undertone.move(to: origin)
        for offset in 1...Int(width) {
            let x = inset + Double(offset)
            let angle = Double(offset) / width * .pi
            let taper = sin(angle)
            let height = amplitude * taper * taper
            let wave = 0.8 * sin(7 * angle - phase) + 0.2 * sin(11 * angle - 1.6 * phase)
            let trailing = 0.74 * sin(6 * angle - 0.83 * phase)
            let counter = 0.52 * sin(5 * angle + 0.61 * phase)
            lead.addLine(to: CGPoint(x: x, y: center + height * wave))
            echo.addLine(to: CGPoint(x: x, y: center + height * trailing))
            undertone.addLine(to: CGPoint(x: x, y: center + height * counter))
        }

        let mint = Color(red: 0.42, green: 1, blue: 0.8)
        let ice = Color(red: 0.47, green: 0.89, blue: 1)
        let light = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [mint.opacity(0.15), mint, Color(red: 0.78, green: 1, blue: 0.96), ice, ice.opacity(0.15)]),
            startPoint: CGPoint(x: inset, y: center), endPoint: CGPoint(x: inset + width, y: center)
        )
        context.opacity = 0.22
        context.stroke(undertone, with: light, lineWidth: 0.8)
        context.opacity = 0.5
        context.stroke(echo, with: light, lineWidth: 1)
        context.opacity = 0.82 + 0.18 * strength
        context.addFilter(.shadow(color: mint.opacity(0.22 + 0.3 * strength), radius: 2.5, x: 0, y: 0))
        context.stroke(lead, with: light, lineWidth: 1.35)
    }
}
