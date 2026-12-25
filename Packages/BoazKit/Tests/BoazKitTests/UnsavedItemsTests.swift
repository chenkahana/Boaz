import Foundation
import Testing
@testable import BoazKit

@Suite("Unsaved sidebar changes")
struct UnsavedItemsTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func tab(_ id: String, title: String = "T", at seconds: TimeInterval = 0, position: Double = 0) -> SidebarItem {
        SidebarItem(id: id, spaceID: "s1", profileID: "p1", parentID: "box", kind: .tab, title: title,
                    position: position, createdAt: t0, modifiedAt: t0 + seconds)
    }

    private func copy(_ items: [SidebarItem], spaces: [String] = ["s1"]) -> Sidebar {
        Sidebar(spaces: spaces.map { Space(id: $0, title: $0, profileID: "p1", position: 0) }, items: items)
    }

    @Test func aNewTabStaysOverACopyReadBeforeItWasSaved() {
        var unsaved = UnsavedItems()
        unsaved.add([tab("new", at: 5, position: 1)])
        #expect(unsaved.applied(to: copy([tab("a")]), now: t0 + 6).items.map(\.id) == ["a", "new"])
        // Once a copy has it, copies decide again.
        #expect(unsaved.applied(to: copy([tab("a"), tab("new", at: 5)]), now: t0 + 6).items.count == 2)
        #expect(unsaved.applied(to: copy([tab("a")]), now: t0 + 6).items.map(\.id) == ["a"])
    }

    @Test func aClosedTabDoesNotComeBack() {
        var unsaved = UnsavedItems()
        var closed = tab("a", at: 5)
        closed.deletedAt = t0 + 5
        unsaved.add([closed])
        #expect(unsaved.applied(to: copy([tab("a")]), now: t0 + 6).items.isEmpty)
    }

    @Test func aNewerCopyWins() {
        var unsaved = UnsavedItems()
        unsaved.add([tab("a", title: "mine", at: 5)])
        #expect(unsaved.applied(to: copy([tab("a", title: "old", at: 4)]), now: t0 + 6).item("a")?.title == "mine")
        #expect(unsaved.applied(to: copy([tab("a", title: "synced", at: 6)]), now: t0 + 6).item("a")?.title == "synced")
    }

    @Test func aTabDeletedElsewhereGoesInTheEnd() {
        var unsaved = UnsavedItems()
        unsaved.add([tab("a")])
        #expect(unsaved.applied(to: copy([]), now: t0 + UnsavedItems.patience).items.isEmpty)
        unsaved.add([tab("a")])
        #expect(unsaved.applied(to: copy([], spaces: []), now: t0).items.isEmpty)
    }

    @Test func aFailedSaveIsForgotten() {
        var unsaved = UnsavedItems()
        unsaved.add([tab("a", at: 1)])
        unsaved.drop([tab("a", at: 0)])
        #expect(unsaved.applied(to: copy([]), now: t0 + 2).items.count == 1)
        unsaved.drop([tab("a", at: 1)])
        #expect(unsaved.applied(to: copy([]), now: t0 + 2).items.isEmpty)
    }

    /// What comes back from the database must count as already shown, or every change redraws the sidebar twice.
    @Test func aSavedChangeShowsTheSame() throws {
        let store = try BoazStore.inMemory()
        let shown = Sidebar(items: [tab("b", position: 1), tab("a", at: 0.123_456_7)])
        try store.save(shown.items)
        let saved = try store.sidebar()
        #expect(saved.shows(shown))
        var renamed = shown
        renamed.upsert(tab("a", title: "Other", at: 0.123_456_7))
        #expect(!saved.shows(renamed))
        renamed.upsert(tab("c"))
        #expect(!saved.shows(renamed))
    }

    @Test func lookupsFollowChanges() {
        var sidebar = copy([tab("a"), tab("b", position: 1)])
        sidebar.upsert(tab("c", position: 0.5))
        #expect(sidebar.children(of: "box").map(\.id) == ["a", "c", "b"])
        var gone = tab("a")
        gone.deletedAt = t0
        sidebar.upsert(gone)
        #expect(sidebar.item("a") == nil)
        #expect(sidebar.item("b")?.position == 1)
        #expect(sidebar.children(of: "box").map(\.id) == ["c", "b"])
        #expect(sidebar.children(of: "none").isEmpty)
    }
}
