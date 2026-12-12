import Foundation

/// The Ask capsule's working indicator and resolve (CK-246, motion slice B1), as pure state over an injected clock.
/// Views read `indicator(at:)`, `glyph`, `chipDelay(index:)`, `answerRise` and `fill` and draw them; nothing here
/// touches the screen. Timing comes from `SpinnerGate`: dots show after 200 ms of waiting and then stay at least 300 ms.
public struct AskCapsuleMotion: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case answered
        case nothing
        case failed
        /// The Mac changed space: the dots stop and the existing stopped line shows.
        case stopped
        /// The question was edited or cleared: the dots dissolve back to the glyph.
        case cancelled
    }

    public enum Phase: Sendable, Equatable {
        case idle
        case working
        case resolved(Outcome)
        /// Apple Intelligence is off, not ready or unsupported: never enters the working state.
        case unavailable
    }

    /// What the glyph slot shows at a given moment.
    public enum Indicator: Sendable, Equatable {
        case none
        /// Three 4 pt brand dots orbiting inside the 16 pt glyph slot.
        case dots
        /// Reduce Motion or Low Power Mode: a static ellipsis next to the existing status text.
        case staticEllipsis
    }

    public enum Fill: Sendable, Equatable {
        /// The existing 0.3 brand fill.
        case translucent
        /// Reduce Transparency: a solid capsule fill.
        case solid
    }

    public static let orbitPeriod: TimeInterval = 1.2
    public static let dotSize: Double = 4
    public static let glyphSlot: Double = 16
    public static let chipStep: TimeInterval = 0.03
    public static let maxChips = 4
    public static let riseDistance: Double = 6
    public static let resolveLimit: TimeInterval = 0.35

    public private(set) var phase: Phase = .idle
    public let available: Bool
    /// Reduce Motion or Low Power Mode: the static fallback replaces the orbit, the rise and the chip stagger.
    public let staticFallback: Bool
    public let reduceTransparency: Bool
    private var gate = SpinnerGate()

    public init(available: Bool = true, reduceMotion: Bool = false, lowPowerMode: Bool = false,
                reduceTransparency: Bool = false) {
        self.available = available
        self.staticFallback = reduceMotion || lowPowerMode
        self.reduceTransparency = reduceTransparency
    }

    /// A question was asked. A submit while working keeps the dots running rather than restarting them.
    public mutating func submit(at now: TimeInterval) {
        guard available else {
            phase = .unavailable
            return
        }
        guard phase != .working else { return }
        phase = .working
        gate.setLoading(true, at: now)
    }

    /// The answer, nothing, a failure, or an interruption. Stopped and cancelled clear the dots at once; the others
    /// let the dots converge within the minimum-visible hold.
    public mutating func resolve(_ outcome: Outcome, at now: TimeInterval) {
        phase = .resolved(outcome)
        switch outcome {
        case .stopped, .cancelled:
            gate = SpinnerGate()
        case .answered, .nothing, .failed:
            gate.setLoading(false, at: now)
        }
    }

    /// The panel or bar closed: the indicator goes at once.
    public mutating func close() {
        gate = SpinnerGate()
        phase = .idle
    }

    public mutating func indicator(at now: TimeInterval) -> Indicator {
        guard gate.isVisible(at: now) else { return .none }
        return staticFallback ? .staticEllipsis : .dots
    }

    /// The glyph under the dots, and the one shown when they are gone. A failure crossfades to the warning triangle.
    public var glyph: String {
        if case .resolved(.failed) = phase { return "exclamationmark.triangle" }
        return "sparkles"
    }

    public var isUnavailable: Bool { phase == .unavailable }

    /// Source chips follow 30 ms apart, at most four; with the static fallback they all appear together.
    public func visibleChips(_ count: Int) -> Int { min(max(count, 0), Self.maxChips) }

    public func chipDelay(index: Int) -> TimeInterval {
        staticFallback ? 0 : Double(max(index, 0)) * Self.chipStep
    }

    /// The answer rises this far from the capsule; with the static fallback it fades in place.
    public var answerRise: Double { staticFallback ? 0 : Self.riseDistance }

    public var fill: Fill { reduceTransparency ? .solid : .translucent }
}
