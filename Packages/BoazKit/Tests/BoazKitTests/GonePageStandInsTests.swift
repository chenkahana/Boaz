import Testing
@testable import BoazKit

@Suite("Gone page stand-ins")
struct GonePageStandInsTests {
    final class Page {}

    @Test func aClosedTabIDNeverProducesAnotherPage() {
        var standIns = GonePageStandIns<Page>()
        var made = 0
        let first = standIns.standIn(for: "tab-a") { made += 1; return Page() }
        for _ in 0..<50 {
            let again = standIns.standIn(for: "tab-a") { made += 1; return Page() }
            #expect(again === first)
        }
        #expect(made == 1)
    }

    @Test func eachClosedTabGetsItsOwnAndReleaseDropsIt() {
        var standIns = GonePageStandIns<Page>()
        let a = standIns.standIn(for: "a") { Page() }
        let b = standIns.standIn(for: "b") { Page() }
        #expect(a !== b)
        #expect(standIns.count == 2)
        standIns.release("a")
        #expect(standIns.count == 1)
        let a2 = standIns.standIn(for: "a") { Page() }
        #expect(a2 !== a)
    }
}
