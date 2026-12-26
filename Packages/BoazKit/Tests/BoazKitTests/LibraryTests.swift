import Foundation
import Testing
@testable import BoazKit

@Suite("Library")
struct LibraryTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_700_000_100)

    private func makeLibrary() throws -> (store: BoazStore, space: Space) {
        let store = try BoazStore.inMemory()
        try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        let space = try store.createSpace(title: "Work", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        return (store, space)
    }

    private func tab(_ id: String, parentID: String?, spaceID: String?, position: Double = 0,
                     lastActiveAt: Date? = nil, deviceID: String? = nil,
                     url: String? = "https://example.com") -> SidebarItem {
        SidebarItem(id: id, spaceID: spaceID, profileID: "p1", parentID: parentID, kind: .tab,
                    title: id, url: url.flatMap(URL.init(string:)), position: position,
                    createdAt: lastActiveAt ?? t0, lastActiveAt: lastActiveAt, modifiedAt: t0,
                    deviceID: deviceID)
    }

    @Test func createSpaceAddsPinnedAndTodayContainers() throws {
        let (store, space) = try makeLibrary()
        let sidebar = try store.sidebar()
        #expect(sidebar.container(.pinned, in: space.id) != nil)
        #expect(sidebar.container(.unpinned, in: space.id) != nil)
    }

    @Test func archiveMovesTabToArchiveAtomically() throws {
        let (store, space) = try makeLibrary()
        let pinned = try #require(store.sidebar().container(.pinned, in: space.id))
        let tab = tab("tab1", parentID: pinned.id, spaceID: space.id)
        try store.save([tab])

        guard case .archived(let entry) = try store.archive(tab, reason: "closed") else {
            Issue.record("expected .archived")
            return
        }
        #expect(entry?.url.absoluteString == "https://example.com")
        #expect(entry?.reason == "closed")
        #expect(try store.sidebar().items.filter { $0.kind == .tab }.isEmpty)
        #expect(try store.archivedItems().count == 1)
    }

    @Test func archivingTwiceIsANoOp() throws {
        let (store, space) = try makeLibrary()
        let pinned = try #require(store.sidebar().container(.pinned, in: space.id))
        let tab = tab("tab1", parentID: pinned.id, spaceID: space.id)
        try store.save([tab])
        _ = try store.archive(tab, reason: "closed")
        let again = try store.archive(tab, reason: "closed")
        guard case .alreadyArchived = again else { Issue.record("second archive was \(again)"); return }
        #expect(try store.archivedItems().count == 1)
    }

    @Test func tabWithoutAddressArchivesWithoutEntry() throws {
        let (store, space) = try makeLibrary()
        let pinned = try #require(store.sidebar().container(.pinned, in: space.id))
        let tab = tab("tab1", parentID: pinned.id, spaceID: space.id, url: nil)
        try store.save([tab])
        guard case .archived(let entry) = try store.archive(tab, reason: "closed") else {
            Issue.record("expected .archived")
            return
        }
        #expect(entry == nil)
        #expect(try store.archivedItems().isEmpty)
    }

    @Test func staleSweepArchivesOldTodayTabsOnly() async throws {
        let (store, space) = try makeLibrary()
        let sidebar = try store.sidebar()
        let pinned = try #require(sidebar.container(.pinned, in: space.id))
        let today = try #require(sidebar.container(.unpinned, in: space.id))
        let old = t1.addingTimeInterval(-2 * 86_400)
        try store.save([
            tab("stale-today", parentID: today.id, spaceID: space.id, lastActiveAt: old),
            tab("fresh-today", parentID: today.id, spaceID: space.id, lastActiveAt: t1),
            tab("stale-pinned", parentID: pinned.id, spaceID: space.id, lastActiveAt: old),
            tab("other-device", parentID: today.id, spaceID: space.id, lastActiveAt: old, deviceID: "d2"),
            SidebarItem.mobileTab(url: URL(string: "https://m.example.com")!, title: "M",
                                  profileID: "p1", deviceID: "d1", at: old),
        ])

        let swept = try await store.archiveStaleTabs(olderThan: 86_400, onDevice: "d1", now: t1)
        #expect(swept == 2)
        let remaining = Set(try store.sidebar().items.filter { $0.kind == .tab }.map(\.id))
        #expect(remaining == Set(["fresh-today", "stale-pinned", "other-device"]))
        #expect(try store.archivedItems().count == 2)
    }

    @Test func eachProfileRecordsItsOwnVisit() async throws {
        let store = try BoazStore.inMemory()
        let url = URL(string: "https://example.com")!
        store.recordVisit(profileID: "p1", url: url, title: nil, at: t0)
        store.recordVisit(profileID: "p2", url: url, title: nil, at: t0.addingTimeInterval(60))
        store.recordVisit(profileID: "p1", url: url, title: nil, at: t0.addingTimeInterval(120))
        let visits = try await store.history()
        #expect(visits.map(\.profileID) == ["p1", "p2"])
        #expect(visits.first?.visitedAt == t0.addingTimeInterval(120))
    }

    @Test func suggestionsListEachAddressOnceNewestFirst() async throws {
        let store = try BoazStore.inMemory()
        for (minute, page) in ["a", "b", "a", "c", "b", "b"].enumerated() {
            store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/\(page)")!, title: "\(page) \(minute)",
                              at: t0.addingTimeInterval(Double(minute) * 1_000))
        }
        #expect(try await store.historySuggestions(matching: "example", limit: 2).map(\.title) == ["b 5", "c 3"])
        #expect(try await store.historySuggestions(matching: "example").map(\.title) == ["b 5", "c 3", "a 2"])
    }

    /// The same 200,000 visits (#336), against the query suggestions used to run.
    @Test func suggestionsStayQuickInALongHistory() async throws {
        let store = try BoazStore.inMemory()
        try await store.writer.write { db in
            try db.execute(sql: """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 200000)
                INSERT INTO historyVisit (id, profileID, url, title, visitedAt)
                SELECT 'v' || i, 'p1', 'https://site.test/page/' || (i % 50000),
                       CASE WHEN i % 40000 = 7 THEN 'needle ' ELSE 'common ' END || i,
                       strftime('%Y-%m-%d %H:%M:%f', 1700000000 + i, 'unixepoch') FROM n
                """)
        }
        func old(_ query: String) async throws -> [HistoryVisit] {
            try await store.writer.read { db in
                try HistoryVisit.fetchAll(db, sql: """
                    SELECT id, profileID, url, title, MAX(visitedAt) AS visitedAt FROM historyVisit
                    WHERE url LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\'
                    GROUP BY url ORDER BY visitedAt DESC LIMIT 5
                    """, arguments: ["%\(query)%", "%\(query)%"])
            }
        }
        for query in ["common", "needle"] {
            let clock = ContinuousClock()
            var before: [HistoryVisit] = [], after: [HistoryVisit] = []
            // The best of five: other tests share the machine, and one run may wait for it.
            var slow = Duration.seconds(60), quick = slow
            for _ in 0..<5 {
                slow = min(slow, try await clock.measure { before = try await old(query) })
                quick = min(quick, try await clock.measure { after = try await store.historySuggestions(matching: query) })
            }
            print("#336 200,000 visits, '\(query)': before \(slow), after \(quick)")
            #expect(after.count == 5)
            #expect(after.map(\.id) == before.map(\.id))
            // A rare word still reads the whole history, so only the common one has to be quicker.
            if query == "common" { #expect(quick * 3 < slow) }
        }
    }

    @Test func deletedPagesMatchOpenOnesWithoutTheirFragment() {
        let open = URL(string: "https://example.com/a#part")!, other = URL(string: "https://example.com/b")!
        let page = HistoryDeletion(profileID: "p1", urls: ["https://example.com/a"]).pageMatcher()
        #expect(page(open) && !page(other))
        let range = Date.distantPast..<Date.distantFuture
        #expect(HistoryDeletion(profileID: "p1", range: range).pageMatcher()(other))
        let ranged = HistoryDeletion(profileID: "p1", range: range, rangeURLs: ["https://example.com/a#top"]).pageMatcher()
        #expect(ranged(open) && !ranged(other))
    }

    @Test func recordVisitCoalescesWithinTenMinutes() async throws {
        let store = try BoazStore.inMemory()
        let url = URL(string: "https://example.com")!
        store.recordVisit(profileID: "p1", url: url, title: nil, at: t0)
        store.recordVisit(profileID: "p1", url: url, title: "Example", at: t0.addingTimeInterval(300))
        store.recordVisit(profileID: "p1", url: url, title: "Example", at: t0.addingTimeInterval(901))
        await store.waitForQueuedWrites()
        let history = try await store.history()
        #expect(history.count == 2)
        #expect(history.first?.title == "Example")
    }

    @Test func historySearchMatchesLiteralSpecialCharacters() async throws {
        let store = try BoazStore.inMemory()
        store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/sale")!,
                          title: "100% cotton", at: t0)
        store.recordVisit(profileID: "p1", url: URL(string: "https://other.example")!,
                          title: "Something else", at: t0)
        await store.waitForQueuedWrites()
        // "%" must match itself, not act as a LIKE wildcard that would match every row.
        let matches = try await store.history(matching: "100%")
        #expect(matches.count == 1)
        #expect(matches.first?.title == "100% cotton")
    }

    @Test func clearHistoryRemovesVisits() async throws {
        let store = try BoazStore.inMemory()
        store.recordVisit(profileID: "p1", url: URL(string: "https://example.com")!, title: nil, at: t0)
        await store.waitForQueuedWrites()
        try store.clearHistory()
        #expect(try await store.history().isEmpty)
    }

    @Test func historyCandidatesReadOnlyTheProfileBestMatchFirst() async throws {
        let store = try BoazStore.inMemory()
        store.recordVisit(profileID: "p1", url: URL(string: "https://www.google.com/travel/flights?q=Milan")!,
                          title: "Flights to Milan", at: t0)
        store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/milan")!, title: "Weekend plans", at: t1)
        store.recordVisit(profileID: "p1", url: URL(string: "https://news.example")!, title: "News", at: t1)
        store.recordVisit(profileID: "p2", url: URL(string: "https://work.example/flights-milan")!,
                          title: "Flights to Milan for work", at: t1)
        await store.waitForQueuedWrites()
        let terms = PageMemoryRetrieval.terms(from: "the tab I used to search flights to Milan")

        let personal = try await store.historyCandidates(profileID: "p1", terms: terms)
        #expect(personal.map(\.title) == ["Flights to Milan", "Weekend plans"])
        #expect(personal.allSatisfy { $0.profileID == "p1" })

        let work = try await store.historyCandidates(profileID: "p2", terms: terms)
        #expect(work.map(\.title) == ["Flights to Milan for work"])
        #expect(try await store.historyCandidates(profileID: "p3", terms: terms).isEmpty)
    }

    @Test func recentHistoryIsOneRowPerAddressNewestFirstPerProfile() async throws {
        let store = try BoazStore.inMemory()
        let news = URL(string: "https://news.example")!
        let weather = URL(string: "https://weather.example")!
        // Two visits to the same address, far enough apart (>10 min) that they stay separate rows.
        store.recordVisit(profileID: "p1", url: news, title: "News", at: t0)
        store.recordVisit(profileID: "p1", url: weather, title: "Weather", at: t0.addingTimeInterval(50))
        store.recordVisit(profileID: "p1", url: news, title: "News", at: t0.addingTimeInterval(2_000))
        store.recordVisit(profileID: "p2", url: URL(string: "https://other.example")!, title: "Other",
                          at: t0.addingTimeInterval(50))
        await store.waitForQueuedWrites()

        let recent = try await store.recentHistory(profileID: "p1")
        // One row per address (its most recent visit), most recently visited first, never another profile's.
        #expect(recent.map(\.title) == ["News", "Weather"])
        #expect(recent.allSatisfy { $0.profileID == "p1" })
        #expect(try await store.recentHistory(profileID: "p2").map(\.title) == ["Other"])

        // A date range keeps only visits inside it; `until` is exclusive.
        let sinceSecondNews = try await store.recentHistory(profileID: "p1", since: t0.addingTimeInterval(1_000))
        #expect(sinceSecondNews.map(\.title) == ["News"])
        let beforeSecondNews = try await store.recentHistory(profileID: "p1", until: t0.addingTimeInterval(1_000))
        #expect(beforeSecondNews.map(\.title) == ["Weather", "News"])
        let onlyFirstNews = try await store.recentHistory(profileID: "p1", since: t0.addingTimeInterval(-10),
                                                           until: t0.addingTimeInterval(40))
        #expect(onlyFirstNews.map(\.title) == ["News"])

        #expect(try await store.recentHistory(profileID: "p1", limit: 1).count == 1)
    }

    @Test func deleteSpaceArchivesItsTabs() throws {
        let (store, space) = try makeLibrary()
        let other = try store.createSpace(title: "Home", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        let pinned = try #require(store.sidebar().container(.pinned, in: space.id))
        try store.save([tab("tab1", parentID: pinned.id, spaceID: space.id)])

        let archived = try store.deleteSpace(space.id)
        #expect(archived == 1)
        #expect(try store.archivedItems().count == 1)
        #expect(try store.sidebar().spaces.map(\.id) == [other.id])
    }

    @Test func lastSpaceCannotBeDeleted() throws {
        let (store, space) = try makeLibrary()
        #expect(try store.deleteSpace(space.id) == 0)
        #expect(try store.sidebar().spaces.count == 1)
    }

    @Test func deletingLastSpaceOfProfileTakesProfileAlong() throws {
        let (store, space) = try makeLibrary()
        try store.save([Profile(id: "p2", name: "Work", isDefault: false, modifiedAt: t0)])
        _ = try store.createSpace(title: "Other", icon: nil, palette: .defaultPalette, profileID: "p2", at: t0)

        _ = try store.deleteSpace(space.id)
        let sidebar = try store.sidebar()
        #expect(sidebar.profiles.map(\.id) == ["p2"])
        #expect(sidebar.spaces.count == 1)
    }

    @Test func adoptMobileStackMovesFiledTabsOutOfSpaces() async throws {
        let (store, space) = try makeLibrary()
        let today = try #require(store.sidebar().container(.unpinned, in: space.id))
        try store.save([tab("tab1", parentID: today.id, spaceID: space.id, deviceID: "phone-1")])

        let moved = try await store.adoptMobileStack(deviceID: "phone-1")
        #expect(moved == 1)
        let item = try #require(store.sidebar().items.first { $0.id == "tab1" })
        #expect(item.spaceID == nil)
        #expect(item.parentID == nil)
        #expect(item.isMobileTab)
    }

    @Test func moveSpaceReorders() throws {
        let (store, space) = try makeLibrary()
        let b = try store.createSpace(title: "B", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        let c = try store.createSpace(title: "C", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        try store.moveSpace(c.id, to: 0)
        #expect(try store.sidebar().spaces.map(\.id) == [c.id, space.id, b.id])
    }
}
