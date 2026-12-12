import Foundation
import Observation

/// The view-facing wrapper around `AskCapsuleMotion` (CK-246). The motion's timing cache is held out of observation,
/// so a view reading `indicator(at:)` on each frame does not cause redraws. `phase` and `holdActive` are observed:
/// a view uses `isAnimating` to decide whether its timeline runs.
///
/// Results are never timed here: `resultVisible` depends on the phase alone, so an answer is shown as soon as it is
/// known, whatever the loading indicator's minimum-visible hold is doing.
@MainActor
@Observable
public final class AskCapsuleClock {
    @ObservationIgnored private var motion: AskCapsuleMotion
    @ObservationIgnored private var holdTask: Task<Void, Never>?

    public private(set) var phase: AskCapsuleMotion.Phase = .idle
    /// True while the loading indicator may still be on screen after a result: the minimum-visible hold.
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

    /// Whether a view's timeline needs frames: working, or the minimum-visible hold after a result.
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
        motion.submit(at: now)
        phase = motion.phase
    }

    public func resolve(_ outcome: AskCapsuleMotion.Outcome, at now: TimeInterval) {
        motion.resolve(outcome, at: now)
        phase = motion.phase
        holdTask?.cancel()
        holdActive = false
        guard phase.resultVisible else { return }
        // Keep the timeline running just long enough for the minimum-visible hold to finish, then let it stop.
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
        motion.close()
        phase = motion.phase
    }

    /// What the glyph slot shows at `now`. Reads the hold timing only; never gates `resultVisible`.
    public func indicator(at now: TimeInterval) -> AskCapsuleMotion.Indicator {
        motion.indicator(at: now)
    }
}
