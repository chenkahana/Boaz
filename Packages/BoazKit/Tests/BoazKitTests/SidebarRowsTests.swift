import Foundation
import Testing
@testable import BoazKit

/// Where a dragged sidebar row would land (`SidebarRows`). Lists are written as "a F(b c) d": F is a folder.
@Suite("Sidebar rows under a drag")
struct SidebarRowsTests {
    private typealias Gap = SidebarRows.Gap
    private typealias Aim = SidebarRows.Aim

    private func item(_ id: String, in parent: String, _ position: Int, folder: Bool = false, open: Bool = true) -> SidebarItem {
        SidebarItem(id: id, spaceID: "s", profileID: "p", parentID: parent, kind: folder ? .folder : .tab,
                    isExpanded: open, position: Double(position))
    }

    /// a, F(b c), d; `open` is whether F is.
    private func list(open: Bool = true, children: [String] = ["b", "c"], groups: Bool = false) -> SidebarRows {
        let top = [item("a", in: "box", 0), item("F", in: "box", 1, folder: true, open: open), item("d", in: "box", 2)]
        let inside = children.enumerated().map { item($1, in: "F", $0) }
        return SidebarRows(top, in: "box", of: Sidebar(items: top + inside), groups: groups)
    }

    private func flat(_ ids: String...) -> SidebarRows {
        let items = ids.enumerated().map { item($1, in: "box", $0) }
        return SidebarRows(items, in: "box", of: Sidebar(items: items))
    }

    @Test func liftingLeavesTheGapWhereTheRowWas() {
        #expect(flat("a", "b", "c").lifting("b").home == Gap(parent: "box", before: "c"))
        #expect(flat("a", "b", "c").lifting("c").home == Gap(parent: "box", before: nil))
        #expect(list().lifting("c").home == Gap(parent: "F", before: nil))
        // A folder goes with what shows under it.
        #expect(list().lifting("F").rows.map(\.id) == ["a", "d"])
        #expect(list().lifting("F").home == Gap(parent: "box", before: "d"))
    }

    @Test func gapPassesARowAtItsMiddle() {
        let rows = flat("a", "b", "c", "d").lifting("b")
        #expect(rows.home == Gap(parent: "box", before: "c"))
        var aim = Aim(gap: rows.home)
        // Down past c's middle, then d's; back up only past the middle of the row now above; and home again.
        for (offset, before) in [(1.9, "c"), (2.4, "c"), (2.6, "d"), (2.4, "d"), (2.1, "d"), (3.4, "d"), (3.6, nil),
                                 (3.1, nil), (2.6, nil), (2.4, "d"), (1.6, "d"), (1.4, "c"), (0.6, "c"), (0.4, "a"),
                                 (-2, "a"), (1.4, "a"), (1.6, "c"), (9, nil), (1.2, "c")] as [(Double, String?)] {
            aim = rows.aim(at: offset, from: aim)
            #expect(aim == Aim(gap: Gap(parent: "box", before: before)), "at \(offset)")
        }
        #expect(aim.gap == rows.home)
    }

    @Test func dragFromElsewhereOpensAGapAtTheNearestBoundary() {
        let rows = flat("a", "b")
        #expect(rows.aim(at: 0.4) == Aim(gap: Gap(parent: "box", before: "a")))
        #expect(rows.aim(at: 0.6) == Aim(gap: Gap(parent: "box", before: "b")))
        #expect(rows.aim(at: 1.6) == Aim(gap: Gap(parent: "box", before: nil)))
        #expect(flat().aim(at: 0) == Aim(gap: Gap(parent: "box", before: nil)))
    }

    @Test func folderTakesTheDropAndLetsTheGapPastItsFarSide() {
        let rows = list(open: false).lifting("a")
        let start = Aim(gap: rows.home)
        // F is in cell 1 while the gap is in cell 0. The gap stays open meanwhile.
        #expect(rows.aim(at: 1.5, from: start) == Aim(gap: start.gap, into: "F"))
        let past = rows.aim(at: 1.8, from: start)
        #expect(past == Aim(gap: Gap(parent: "box", before: "d")))
        // F is in cell 0 now, so back up it's the upper quarter that lets the gap past.
        #expect(rows.aim(at: 0.5, from: past) == Aim(gap: past.gap, into: "F"))
        #expect(rows.aim(at: 0.1, from: past) == start)
    }

    @Test func openFolderShowsTheGapBetweenItsRows() {
        let rows = list().lifting("a")
        // Past the header's middle the gap is the folder's first row; back above it, before the folder.
        let first = rows.aim(at: 1.6, from: Aim(gap: rows.home))
        #expect(first == Aim(gap: Gap(parent: "F", before: "b")))
        #expect(rows.aim(at: 0.6, from: first) == first)
        #expect(rows.aim(at: 0.4, from: first) == Aim(gap: rows.home))
    }

    @Test func folderEndIsInsideAboveAndAfterBelow() {
        // The gap in cell 4, between c and d.
        let rows = list()
        let current = Aim(gap: Gap(parent: "box", before: "d"))
        #expect(rows.aim(at: 4.2, from: current) == Aim(gap: Gap(parent: "F", before: nil)))
        #expect(rows.aim(at: 4.8, from: current) == Aim(gap: Gap(parent: "box", before: "d")))
        #expect(rows.aim(at: 2.4, from: current) == Aim(gap: Gap(parent: "F", before: "b")))
    }

    @Test func aNudgeInItsOwnCellGoesHome() {
        // The last tab in a folder, moved within its own cell, stays in the folder.
        let rows = list().lifting("c")
        for offset in [3.05, 3.5, 3.95] { #expect(rows.aim(at: offset, from: Aim(gap: rows.home)) == Aim(gap: rows.home)) }
        // Back up from further down, that cell is right after the folder, and its top is home.
        let below = Aim(gap: Gap(parent: "box", before: nil)), after = Aim(gap: Gap(parent: "box", before: "d"))
        #expect(rows.aim(at: 3.4, from: below) == after)
        #expect(rows.aim(at: 3.9, from: after) == after)
        #expect(rows.aim(at: 3.2, from: after) == Aim(gap: rows.home))
        // After the folder is home for the tab that was there: it never goes in the folder from its own cell.
        let last = list().lifting("d")
        for offset in [4.6, 4.9] { #expect(last.aim(at: offset, from: Aim(gap: Gap(parent: "F", before: "c"))) == Aim(gap: last.home)) }
        // Its only tab as well, and an open folder left empty has no hint while its tab is held.
        let only = list(children: ["b"], groups: true).lifting("b")
        #expect(only.rows.map(\.id) == ["a", "F", "d"])
        #expect(only.aim(at: 2.9, from: Aim(gap: only.home)) == Aim(gap: Gap(parent: "F", before: nil)))
    }

    @Test func emptyGroupTakesTabsOnItsHint() {
        let rows = list(children: [], groups: true).lifting("a")
        #expect(rows.rows.map(\.id) == ["F", "F.hint", "d"])
        let start = Aim(gap: rows.home)
        #expect(rows.aim(at: 1.9, from: start) == Aim(gap: start.gap, into: "F"))
        #expect(rows.aim(at: 2.5, from: start) == Aim(gap: start.gap, into: "F"))
        #expect(rows.aim(at: 3.6, from: start) == Aim(gap: Gap(parent: "box", before: nil)))
        #expect(rows.aim(at: 2.4, from: Aim(gap: Gap(parent: "box", before: nil))) == Aim(gap: Gap(parent: "box", before: "d")))
    }

    @Test func groupsDontNest() {
        let rows = list(groups: true)
        // Anywhere in the group, a held group lands before it; past its last tab, after it.
        #expect(rows.aim(at: 1.4, nests: false) == Aim(gap: Gap(parent: "box", before: "F")))
        #expect(rows.aim(at: 3.4, nests: false) == Aim(gap: Gap(parent: "box", before: "F")))
        #expect(rows.aim(at: 4.1, nests: false) == Aim(gap: Gap(parent: "box", before: "d")))
    }

    /// Asking again for a still pointer changes nothing, so the rows don't flicker.
    @Test(arguments: [true, false]) func aStillPointerNeverFlickers(nests: Bool) {
        for rows in [list(), list(open: false), list(children: [], groups: true), list().lifting("a"), list().lifting("c")] {
            for step in -4...50 {
                let offset = Double(step) / 8
                var aim = rows.aim(at: offset, nests: nests)
                aim = rows.aim(at: offset, from: aim, nests: nests)
                #expect(rows.aim(at: offset, from: aim, nests: nests) == aim, "at \(offset)")
            }
        }
    }

    @Test func scrollsNearTheEdges() {
        #expect(SidebarRows.scrollStep(at: 110, top: 100, bottom: 500) < 0)
        #expect(SidebarRows.scrollStep(at: 300, top: 100, bottom: 500) == 0)
        #expect(SidebarRows.scrollStep(at: 490, top: 100, bottom: 500) > 0)
        #expect(SidebarRows.scrollStep(at: 90, top: 100, bottom: 500) == 0)
    }
}
