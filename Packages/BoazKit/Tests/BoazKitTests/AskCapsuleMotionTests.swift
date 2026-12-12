import Testing
@testable import BoazKit

@Suite("Ask capsule motion (CK-246)")
struct AskCapsuleMotionTests {
    @Test func fastAnswerNeverShowsDots() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        motion.resolve(.answered, at: 0.15)
        do { let v = motion.indicator(at: 0.15); #expect(v == .none) }
        do { let v = motion.indicator(at: 1); #expect(v == .none) }
        #expect(motion.phase == .resolved(.answered))
    }

    @Test func waitingUnder200msShowsNoIndicator() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 0.19); #expect(v == .none) }
        do { let v = motion.indicator(at: 0.2); #expect(v == .dots) }
    }

    @Test func dotsHoldAtLeast300msThenDropAfterTheAnswer() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 0.2); #expect(v == .dots) }
        motion.resolve(.answered, at: 0.25)
        do { let v = motion.indicator(at: 0.49); #expect(v == .dots) }
        do { let v = motion.indicator(at: 0.5); #expect(v == .none) }
    }

    @Test func nothingMatchedConvergesBackToSparkles() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        motion.resolve(.nothing, at: 0.5)
        #expect(motion.glyph == "sparkles")
        do { let v = motion.indicator(at: 0.5); #expect(v == .none) }
    }

    @Test func failureStopsTheDotsAndCrossfadesToTheWarningGlyph() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 0.3); #expect(v == .dots) }
        motion.resolve(.failed, at: 0.3)
        #expect(motion.glyph == "exclamationmark.triangle")
        do { let v = motion.indicator(at: 0.6); #expect(v == .none) }
    }

    @Test func editingCancelsAndDissolvesAtOnce() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 1); #expect(v == .dots) }
        motion.resolve(.cancelled, at: 1)
        do { let v = motion.indicator(at: 1); #expect(v == .none) }
        #expect(motion.glyph == "sparkles")
    }

    @Test func spaceSwitchStopsTheDotsAtOnce() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 1); #expect(v == .dots) }
        motion.resolve(.stopped, at: 1)
        do { let v = motion.indicator(at: 1); #expect(v == .none) }
    }

    @Test func closingRemovesTheIndicatorImmediately() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        do { let v = motion.indicator(at: 1); #expect(v == .dots) }
        motion.close()
        do { let v = motion.indicator(at: 1); #expect(v == .none) }
        #expect(motion.phase == .idle)
    }

    @Test func submitWhileWorkingKeepsTheDotsRunning() {
        var motion = AskCapsuleMotion()
        motion.submit(at: 0)
        motion.submit(at: 0.5)
        do { let v = motion.indicator(at: 1); #expect(v == .dots) }
        #expect(motion.phase == .working)
    }

    @Test func unavailableNeverEntersTheWorkingState() {
        var motion = AskCapsuleMotion(available: false)
        motion.submit(at: 0)
        #expect(motion.phase == .unavailable)
        #expect(motion.isUnavailable)
        do { let v = motion.indicator(at: 5); #expect(v == .none) }
        #expect(motion.glyph == "sparkles")
    }

    @Test func reduceMotionAndLowPowerUseTheStaticEllipsis() {
        var reduced = AskCapsuleMotion(reduceMotion: true)
        reduced.submit(at: 0)
        do { let v = reduced.indicator(at: 0.3); #expect(v == .staticEllipsis) }

        var lowPower = AskCapsuleMotion(lowPowerMode: true)
        lowPower.submit(at: 0)
        do { let v = lowPower.indicator(at: 0.3); #expect(v == .staticEllipsis) }
    }

    @Test func staticFallbackHasNoRiseAndShowsChipsTogether() {
        let reduced = AskCapsuleMotion(reduceMotion: true)
        #expect(reduced.answerRise == 0)
        #expect(reduced.chipDelay(index: 3) == 0)
    }

    @Test func fullMotionRisesSixPointsAndStaggersChips() {
        let full = AskCapsuleMotion()
        #expect(full.answerRise == 6)
        #expect(abs(full.chipDelay(index: 0)) < 1e-9)
        #expect(abs(full.chipDelay(index: 3) - 0.09) < 1e-9)
    }

    @Test func atMostFourChipsAppear() {
        let motion = AskCapsuleMotion()
        #expect(motion.visibleChips(7) == 4)
        #expect(motion.visibleChips(2) == 2)
        #expect(motion.visibleChips(-1) == 0)
    }

    @Test func reduceTransparencyUsesASolidFill() {
        #expect(AskCapsuleMotion(reduceTransparency: true).fill == .solid)
        #expect(AskCapsuleMotion().fill == .translucent)
    }
}
