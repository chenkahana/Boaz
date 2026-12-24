import Testing
@testable import BoazKit

@Suite("Tabs picked with ⌘ and ⇧")
struct TabSelectionTests {
    private let order = ["a", "b", "c", "d", "e"]

    @Test func commandAddsAndDropsOne() {
        var selection = TabSelection()
        selection.toggle("c", open: "a")
        selection.toggle("e", open: "a")
        #expect(selection.ids == ["a", "c", "e"])
        selection.toggle("c", open: "a")
        #expect(selection.ids == ["a", "e"])
    }

    @Test func shiftPicksEverythingBetweenEitherWay() {
        var down = TabSelection(), up = TabSelection()
        down.extend(to: "d", in: order, open: "b")
        #expect(down.ids == ["b", "c", "d"])
        up.extend(to: "b", in: order, open: "d")
        #expect(up.ids == ["b", "c", "d"])
    }

    @Test func shiftAgainMovesTheEndOfTheRange() {
        var selection = TabSelection()
        selection.extend(to: "e", in: order, open: "c")
        selection.extend(to: "d", in: order, open: "c")
        #expect(selection.ids == ["c", "d"])
        selection.extend(to: "a", in: order, open: "c")
        #expect(selection.ids == ["a", "b", "c"])
    }

    @Test func shiftStartsAtTheLastCommandClickAndKeepsTheRest() {
        var selection = TabSelection()
        selection.toggle("c", open: "a")
        selection.extend(to: "e", in: order, open: "a")
        #expect(selection.ids == ["a", "c", "d", "e"])
        selection.extend(to: "d", in: order, open: "a")
        #expect(selection.ids == ["a", "c", "d"])
    }

    @Test func withNoOpenTabTheFirstClickStartsIt() {
        var selection = TabSelection()
        selection.extend(to: "b", in: order, open: nil)
        #expect(selection.ids == ["b"])
        selection.extend(to: "d", in: order, open: nil)
        #expect(selection.ids == ["b", "c", "d"])
    }

    @Test func aStartNoLongerShownBeginsAgain() {
        var selection = TabSelection()
        selection.extend(to: "d", in: order, open: "hidden")
        #expect(selection.ids == ["hidden", "d"])
        selection.extend(to: "e", in: order, open: "hidden")
        #expect(selection.ids == ["hidden", "d", "e"])
    }
}
