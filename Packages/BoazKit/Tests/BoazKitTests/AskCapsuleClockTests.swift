import Testing
@testable import BoazKit

@MainActor
@Suite("Ask capsule clock (CK-246)")
struct AskCapsuleClockTests {
    @Test func resultIsVisibleWhileTheHoldStillShowsDots() {
        let clock = AskCapsuleClock()
        clock.submit(at: 0)
        #expect(clock.indicator(at: 0.2) == .dots)
        clock.resolve(.answered, at: 0.25)
        #expect(clock.resultVisible)
        #expect(clock.indicator(at: 0.3) == .dots)
    }

    @Test func timelineRunsOnlyWhileWorkingOrHolding() {
        let clock = AskCapsuleClock()
        #expect(!clock.isAnimating)
        clock.submit(at: 0)
        #expect(clock.isAnimating)
        clock.close()
        #expect(!clock.isAnimating)
    }

    @Test func staticFallbackShowsTheEllipsis() {
        let clock = AskCapsuleClock()
        clock.configure(available: true, reduceMotion: true, lowPowerMode: false, reduceTransparency: false)
        clock.submit(at: 0)
        #expect(clock.indicator(at: 0.3) == .staticEllipsis)
        #expect(clock.answerRise == 0)
    }

    @Test func lowPowerAlsoUsesTheStaticFallback() {
        let clock = AskCapsuleClock()
        clock.configure(available: true, reduceMotion: false, lowPowerMode: true, reduceTransparency: false)
        #expect(clock.staticFallback)
    }

    @Test func closeRemovesTheIndicatorAtOnce() {
        let clock = AskCapsuleClock()
        clock.submit(at: 0)
        #expect(clock.indicator(at: 1) == .dots)
        clock.close()
        #expect(clock.indicator(at: 1) == .none)
        #expect(!clock.resultVisible)
    }

    @Test func unavailableNeverShowsDots() {
        let clock = AskCapsuleClock()
        clock.configure(available: false, reduceMotion: false, lowPowerMode: false, reduceTransparency: false)
        clock.submit(at: 0)
        #expect(clock.isUnavailable)
        #expect(clock.indicator(at: 5) == .none)
    }
}

@MainActor
@Suite("Ask capsule convergence (CK-246)")
struct AskCapsuleConvergenceTests {
    @Test func dotsConvergeToTheCentreWithinTheWindowAndNeverHoldTheResult() {
        let clock = AskCapsuleClock()
        clock.submit(at: 0)
        #expect(clock.indicator(at: 0.2) == .dots)
        #expect(clock.convergence(at: 0.2) == 0)
        clock.resolve(.answered, at: 0.25)
        // The answer is available at the moment of resolve, whatever the dots are doing.
        #expect(clock.resultVisible)
        #expect(clock.convergence(at: 0.25) == 0)
        let mid = clock.convergence(at: 0.4)
        #expect(mid > 0 && mid < 1)
        #expect(clock.convergence(at: 0.6) == 1)
        // The dots run out after the window, then the glyph returns.
        #expect(clock.indicator(at: 0.5) == .dots)
        #expect(clock.indicator(at: 0.6) == .none)
        #expect(clock.glyph == "sparkles")
    }

    @Test func fastAnswerHasNoConvergence() {
        let clock = AskCapsuleClock()
        clock.submit(at: 0)
        clock.resolve(.answered, at: 0.1)
        #expect(clock.resultVisible)
        #expect(clock.convergence(at: 0.1) == 1)
        #expect(clock.indicator(at: 0.2) == .none)
    }

    @Test func failureKeepsTheWarningGlyphAfterTheDots() {
        let clock = AskCapsuleClock()
        clock.submit(at: 0)
        _ = clock.indicator(at: 0.3)
        clock.resolve(.failed, at: 0.3)
        #expect(clock.glyph == "exclamationmark.triangle")
        #expect(clock.resultVisible)
    }
}
