import Foundation
import Observation

/// The view-facing wrapper around `AskCapsuleMotion` (CK-246). The motion's timing cache is held out of observation,
/// so a view reading `indicator(at:)` on each frame does not cause redraws. `phase` and `holdActive` are observed:
/// a view uses `isAnimating` to decide whether its timeline runs.
///
/// Results are never timed here: `resultVisible` depends on the phase alone, so an answer is shown as soon as it is
/// known. Only the loading indicator converges, over `AskCapsuleMotion.holdAfterResult` after the result, and it
/// never holds a result back.
@MainActor
@Observable
public final class AskCapsuleClock {
    @ObservationIgnored private var motion: AskCapsuleMotion
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    /// When the dots began converging: set only if the dots were on screen when the result arrived.
    @ObservationIgnored private var convergeFrom: TimeInterval?

    public private(set) var phase: AskCapsuleMotion.Phase = .idle
    /// True while the loading indicator may still be on screen after a result: the convergence window.
    public private(set) var holdActive = false

    public init(available: Bool = true, reduceMotion: Bool = false, lowPowerMode: Bool = false,
                reduceTransparency: Bool = false) {
        motion = AskCapsuleMotion(available: available, reduceMotion: reduceMotion, lowPowerMode: lowPowerMode,
                                  reduceTransparency: reduceTransparency)
    }

    /// The clock the views pass to `submit`, `resolve` and `indicator`.
    public nonisolated static var now: TimeInterval { Date.timeIntervalSinceReferenceDate }

    /// Settings read when a question starts: Apple Intelligence readiness, Reduce Motion, Low Power Mode and
    /// Reduce Transparency. Changing them while working keeps the running state.
    public func configure(available: Bool, reduceMotion: Bool, lowPowerMode: Bool, reduceTransparency: Bool) {
        motion.available = available
        motion.staticFallback = reduceMotion || lowPowerMode
        motion.reduceTransparency = reduceTransparency
    }

    /// Whether a view's timeline needs frames: working, or the convergence window after a result.
    public var isAnimating: Bool { phase == .working || holdActive }

    public var resultVisible: Bool { phase.resultVisible }

    public var glyph: String { phase.glyph }

    public var isUnavailable: Bool { phase.isUnavailable }

    public var staticFallback: Bool { motion.staticFallback }

    public var answerRise: Double { motion.answerRise }

    public var fill: AskCapsuleMotion.Fill { motion.fill }

    public func visibleChips(_ count: Int) -> Int { motion.visibleChips(count) }

    public func chipDelay(index: Int) -> TimeInterval { motion.chipDelay(index: index) }

    public func submit(at now: TimeInterval) {
        holdTask?.cancel()
        holdActive = false
        convergeFrom = nil
        motion.submit(at: now)
        phase = motion.phase
    }

    public func resolve(_ outcome: AskCapsuleMotion.Outcome, at now: TimeInterval) {
        let wasShowing = motion.indicator(at: now) != .none
        motion.resolve(outcome, at: now)
        phase = motion.phase
        holdTask?.cancel()
        convergeFrom = wasShowing && phase.resultVisible ? now : nil
        guard phase.resultVisible else {
            holdActive = false
            return
        }
        // Keep the timeline running for the convergence window, then let it stop.
        holdActive = true
        holdTask = Task {
            try? await Task.sleep(for: .milliseconds(Int(AskCapsuleMotion.holdAfterResult * 1000) + 50))
            guard !Task.isCancelled else { return }
            holdActive = false
        }
    }

    public func close() {
        holdTask?.cancel()
        holdActive = false
        convergeFrom = nil
        motion.close()
        phase = motion.phase
    }

    /// What the glyph slot shows at `now`. Within the convergence window the dots stay (converging), even after the
    /// minimum-visible hold would have ended; the window is no longer than the hold, so the minimum still holds.
    public func indicator(at now: TimeInterval) -> AskCapsuleMotion.Indicator {
        if let start = convergeFrom, now < start + AskCapsuleMotion.holdAfterResult {
            return motion.staticFallback ? .staticEllipsis : .dots
        }
        return motion.indicator(at: now)
    }

    /// How far the dots have converged to the centre, 0 while orbiting and 1 once merged. Eased; never gates a result.
    public func convergence(at now: TimeInterval) -> Double {
        guard phase.resultVisible else { return 0 }
        guard let start = convergeFrom else { return 1 }
        let progress = min(1, max(0, (now - start) / AskCapsuleMotion.holdAfterResult))
        return 1 - (1 - progress) * (1 - progress)
    }
}
