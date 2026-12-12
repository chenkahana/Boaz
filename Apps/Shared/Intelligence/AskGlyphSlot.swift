import BoazKit
import SwiftUI

/// The Ask capsule's glyph slot (CK-246), shared by the Mac command bar and the iPhone search panel: the sparkles
/// glyph, or three brand dots orbiting and merging inside the 16 pt slot while Ask works, or a static ellipsis under
/// Reduce Motion and Low Power Mode. The timeline runs only while `clock.isAnimating`, so an idle bar draws nothing
/// per frame. Its size never changes between states, so the capsule does not move.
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
            AskOrbitDots(now: now, tint: tint, converging: clock.resultVisible)
        }
    }
}

/// Three 4 pt dots on a 1.2 s loop, blurred so they merge where they meet. Once a result is in they converge to the
/// centre; the glyph slot then returns to the sparkles or warning glyph when the hold ends.
private struct AskOrbitDots: View {
    let now: TimeInterval
    let tint: Color
    let converging: Bool

    var body: some View {
        Canvas { context, canvasSize in
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let turn = now.truncatingRemainder(dividingBy: AskCapsuleMotion.orbitPeriod) / AskCapsuleMotion.orbitPeriod
            let radius: CGFloat = converging ? 0 : (CGFloat(AskCapsuleMotion.glyphSlot) - CGFloat(AskCapsuleMotion.dotSize)) / 2 * 0.7
            let dot = CGFloat(AskCapsuleMotion.dotSize)
            for index in 0..<3 {
                let angle = (turn + Double(index) / 3) * 2 * Double.pi
                let x = center.x + CGFloat(cos(angle)) * radius
                let y = center.y + CGFloat(sin(angle)) * radius
                let rect = CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)
                context.fill(Path(ellipseIn: rect), with: .color(tint))
            }
        }
        // Approximates the blur-then-threshold merge; the exact alpha threshold is checked on the Mac (pending).
        .compositingGroup()
        .blur(radius: 2)
        .frame(width: CGFloat(AskCapsuleMotion.glyphSlot), height: CGFloat(AskCapsuleMotion.glyphSlot))
    }
}
