import BoazKit
import SwiftUI

/// The Ask capsule's glyph slot (CK-246), shared by the Mac command bar and the iPhone search panel: the sparkles
/// glyph, or three brand dots orbiting and merging inside the 16 pt slot while Ask works, or a static ellipsis under
/// Reduce Motion and Low Power Mode. The timeline runs only while `clock.isAnimating`, so an idle bar draws nothing
/// per frame. The slot's frame is fixed in every state, so the capsule does not move.
struct AskGlyphSlot: View {
    let clock: AskCapsuleClock
    let tint: Color
    /// The glyph's point size; the slot itself stays 16 pt.
    let size: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !clock.isAnimating)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            slot(clock.indicator(at: now), now: now)
        }
        .frame(width: CGFloat(AskCapsuleMotion.glyphSlot), height: CGFloat(AskCapsuleMotion.glyphSlot))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func slot(_ indicator: AskCapsuleMotion.Indicator, now: TimeInterval) -> some View {
        switch indicator {
        case .none:
            Image(systemName: clock.glyph)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(clock.isUnavailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint))
                .contentTransition(.symbolEffect(.replace))
        case .staticEllipsis:
            Image(systemName: "ellipsis")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint)
        case .dots:
            AskOrbitDots(now: now, tint: tint, convergence: clock.convergence(at: now))
        }
    }
}

/// Three 4 pt dots on a 1.2 s loop. Each frame is drawn with a 2 pt blur and then an alpha threshold, so the dots
/// merge into one blob where they meet, as the ticket specifies. Once a result is in, `convergence` pulls them to
/// the centre.
private struct AskOrbitDots: View {
    let now: TimeInterval
    let tint: Color
    /// 0 while orbiting, 1 when merged at the centre.
    let convergence: Double

    var body: some View {
        Canvas { context, canvasSize in
            context.addFilter(.blur(radius: 2))
            context.addFilter(.alphaThreshold(min: 0.5))
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let turn = now.truncatingRemainder(dividingBy: AskCapsuleMotion.orbitPeriod) / AskCapsuleMotion.orbitPeriod
            let orbit = (CGFloat(AskCapsuleMotion.glyphSlot) - CGFloat(AskCapsuleMotion.dotSize)) / 2 * 0.7
            let radius = orbit * CGFloat(1 - convergence)
            let dot = CGFloat(AskCapsuleMotion.dotSize)
            for index in 0..<3 {
                let angle = (turn + Double(index) / 3) * 2 * Double.pi
                let x = center.x + CGFloat(cos(angle)) * radius
                let y = center.y + CGFloat(sin(angle)) * radius
                let rect = CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)
                context.fill(Path(ellipseIn: rect), with: .color(tint))
            }
        }
        .frame(width: CGFloat(AskCapsuleMotion.glyphSlot), height: CGFloat(AskCapsuleMotion.glyphSlot))
    }
}
