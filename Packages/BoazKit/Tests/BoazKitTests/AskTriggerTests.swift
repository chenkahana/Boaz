import Testing
@testable import BoazKit

@Suite("AskTrigger")
struct AskTriggerTests {
    private func enters(_ old: String, _ new: String, aiFeaturesShown: Bool = true, isPrivate: Bool = false) -> Bool {
        AskTrigger.enters(from: old, to: new, aiFeaturesShown: aiFeaturesShown, isPrivate: isPrivate)
    }

    @Test func secondTypedDotEnters() {
        #expect(enters(".", ".."))
    }

    @Test func pastedDotsDoNot() {
        #expect(!enters("", ".."))
    }

    @Test func textThatOnlyContainsDotsDoesNot() {
        #expect(!enters("a.", "a.."))
        #expect(!enters("../note", "../notes"))
        #expect(!enters(".", "../notes"))
        #expect(!enters("2.", "2..3"))
        #expect(!enters("version 2.", "version 2.."))
        #expect(!enters("..", "..."))
    }

    @Test func privateTabOrAIOffDoesNot() {
        #expect(!enters(".", "..", isPrivate: true))
        #expect(!enters(".", "..", aiFeaturesShown: false))
    }
}
