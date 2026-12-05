import Foundation
import GRDB
import Testing
@testable import BoazKit

/// PLAN-21 page states: a summary of every meaningful state of a page the user stays on, appended, never
/// overwritten; the same content seen again only moves `lastSeenAt`.
@Suite("Page memory states")
struct PageMemoryStateTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
    private let url = URL(string: "https://www.skyscanner.net/transport/flights/dfw/cdg")!

    private static let flights = """
        Dallas to Paris, Sunday 14 December
        Updated 5 minutes ago
        Cheapest: American Airlines, nonstop, DFW 17:40 to CDG 09:15, £445
        Best: Air France, nonstop, DFW 15:55 to CDG 07:30, £468
        Fastest: Delta via ATL, DFW 06:10 to CDG 08:55, £512
        1,234 views · Prices include taxes and fees
        """

    /// A word of letters only (a number would make it one of the page's facts).
    private static func word(_ n: Int) -> String {
        var n = n, letters = ""
        repeat {
            letters.append(Character(UnicodeScalar(UInt8(97 + n % 26))))
            n /= 26
        } while n > 0
        return "w" + letters
    }

    private static let longPage = (1...300).map(word).joined(separator: " ")

    private func state(_ text: String, summary: String, at date: Date, profileID: String = "p1",
                       spaceID: String? = "s1", url: URL? = nil) -> PageMemoryState {
        let url = url ?? self.url
        return PageMemoryState(profileID: profileID, spaceID: spaceID, url: url, host: url.host() ?? "",
                               title: "Skyscanner", summary: summary,
                               fingerprint: PageMemoryStateFingerprint(text: text), language: nil, vector: nil,
                               capturedAt: date)
    }

    private func storeWithProfile() throws -> BoazStore {
        let store = try BoazStore.inMemory()
        try store.save([
            Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0),
            Space(id: "s1", title: "Home", profileID: "p1", position: 0, modifiedAt: t0),
            Space(id: "s2", title: "Work", profileID: "p1", position: 1, modifiedAt: t0),
        ])
        return store
    }

    // MARK: Migration

    @Test func v14KeepsEveryEarlierRow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BoazKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("boaz.sqlite").path
        do {
            let queue = try DatabaseQueue(path: path)
            try BoazStore.migrator.migrate(queue, upTo: "v13-page-summary-sync")
            let store = try BoazStore(writer: queue, migrate: false)
            try store.save([
                Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0),
                Space(id: "s1", title: "Home", profileID: "p1", position: 0, modifiedAt: t0),
            ])
            store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/read")!, title: "Read", at: t0)
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO pageMemory (id, profileID, spaceID, url, host, title, text, contentHash, language,
                        vector, summary, capturedAt, lastVisitedAt)
                    VALUES ('m1', 'p1', 's1', 'https://example.com/read', 'example.com', 'Read', 'Text', 'hash',
                        NULL, NULL, 'A summary.', '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000');
                    INSERT INTO pageSummary (id, profileID, deviceID, url, title, summary, visitedAt, modifiedAt)
                    VALUES ('ps1', 'p1', 'phone', 'https://example.com/phone', 'Phone', 'Read on the phone.',
                        '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000');
                    """)
            }
            try store.resetSyncState(reuploadAll: false)
            try queue.close()
        }

        let store = try BoazStore(writer: DatabaseQueue(path: path))
        #expect(try store.sidebar().profiles.map(\.id) == ["p1"])
        #expect(try store.sidebar().spaces.map(\.id) == ["s1"])
        #expect(try store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM historyVisit") } == 1)
        let page = try store.writer.read { db in try PageMemory.fetchOne(db, key: "m1") }
        #expect(page?.summary == "A summary." && page?.text == "Text")
        #expect(try store.writer.read { db in try PageSummary.fetchOne(db, key: "ps1")?.summary } == "Read on the phone.")
        #expect(try store.writer.read { db in try PageMemoryState.fetchCount(db) } == 0)
        // Local only: the new table queues nothing for sync.
        #expect(try store.pendingSyncChanges().isEmpty)
    }

    // MARK: Appending

    @Test func statesAppendAndNeverOverwrite() async throws {
        let store = try storeWithProfile()
        let cheaper = Self.flights.replacingOccurrences(of: "£445", with: "£412")
        #expect(try await store.appendPageState(state(Self.flights, summary: "DFW→CDG from £445.", at: t0)))
        #expect(try await store.appendPageState(state(cheaper, summary: "DFW→CDG from £412.", at: t0 + 60)))
        let states = try await store.pageStates(profileID: "p1", url: url)
        #expect(states.map(\.summary) == ["DFW→CDG from £412.", "DFW→CDG from £445."])
        #expect(states.map(\.capturedAt) == [t0 + 60, t0])
        // The text itself is never kept.
        let columns = try await store.writer.read { db in try db.columns(in: "pageMemoryState").map(\.name) }
        #expect(!columns.contains("text") && !columns.contains("html"))
    }

    @Test func identicalContentAddsNoRowAndMovesLastSeen() async throws {
        let store = try storeWithProfile()
        try await store.appendPageState(state(Self.flights, summary: "From £445.", at: t0))
        let fingerprint = PageMemoryStateFingerprint(text: Self.flights)
        #expect(try await store.touchPageState(profileID: "p1", url: url, fingerprint: fingerprint, at: t0 + 30))
        // A whitespace-only difference is the same text.
        let respaced = Self.flights.replacingOccurrences(of: ", ", with: ",   ")
        #expect(try await !store.appendPageState(state(respaced, summary: "Again.", at: t0 + 45)))
        let states = try await store.pageStates(profileID: "p1", url: url)
        #expect(states.count == 1)
        #expect(states.first?.summary == "From £445.")
        #expect(states.first?.capturedAt == t0)
        #expect(states.first?.lastSeenAt == t0 + 45)
    }

    @Test func noiseOnlyChangeIsTheSameState() async throws {
        let store = try storeWithProfile()
        let earlier = Self.flights + "\nLocal time 14:04:10"
        try await store.appendPageState(state(earlier, summary: "From £445.", at: t0))
        let noisy = Self.flights
            .replacingOccurrences(of: "Updated 5 minutes ago", with: "Updated 12 minutes ago")
            .replacingOccurrences(of: "1,234 views", with: "1,301 views")
            + "\nLocal time 14:05:33"
        #expect(PageMemoryStateFingerprint(text: noisy).textHash == PageMemoryStateFingerprint(text: earlier).textHash)
        #expect(try await store.touchPageState(profileID: "p1", url: url,
                                               fingerprint: PageMemoryStateFingerprint(text: noisy), at: t0 + 20))
        #expect(try await store.pageStateCount() == 1)
    }

    @Test func aPriceChangeIsANewState() async throws {
        let store = try storeWithProfile()
        try await store.appendPageState(state(Self.flights, summary: "From £445.", at: t0))
        let cheaper = PageMemoryStateFingerprint(text: Self.flights.replacingOccurrences(of: "£445", with: "£412"))
        #expect(try await !store.touchPageState(profileID: "p1", url: url, fingerprint: cheaper, at: t0 + 20))
        let states = try await store.pageStates(profileID: "p1", url: url)
        #expect(states.count == 1 && states.first?.lastSeenAt == t0) // untouched: it's no longer what the page shows
    }

    @Test func smallWordEditIsTheSameStateAndARewriteIsNot() {
        let base = PageMemoryStateFingerprint(text: Self.longPage)
        let edited = PageMemoryStateFingerprint(text: (1...300).map { $0 == 150 ? "other" : Self.word($0) }
            .joined(separator: " "))
        #expect(base.textHash != edited.textHash)
        #expect(base.isSameState(as: edited))
        let rewritten = (1...300).map { $0 % 3 == 0 ? "x" + Self.word($0) : Self.word($0) }.joined(separator: " ")
        #expect(!base.isSameState(as: PageMemoryStateFingerprint(text: rewritten)))
    }

    @Test func revisitWithTheSameContentAddsNoRow() async throws {
        let retrieval = PageMemoryRetrieval(store: try storeWithProfile(), embedder: FakeEmbedder())
        let fingerprint = PageMemoryStateFingerprint(text: Self.flights)
        #expect(try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: url, title: "Skyscanner",
                                                  host: "skyscanner.net", summary: "From £445.",
                                                  fingerprint: fingerprint, capturedAt: t0))
        // Back three hours later, from another address form of the same page (a fragment).
        let later = t0 + 3 * 3_600
        var again = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        again.fragment = "results"
        #expect(try await retrieval.touchState(profileID: "p1", url: again.url!, fingerprint: fingerprint, at: later))
        #expect(try await !retrieval.rememberState(profileID: "p1", spaceID: "s1", url: url, title: "Skyscanner",
                                                   host: "skyscanner.net", summary: "Same.",
                                                   fingerprint: fingerprint, capturedAt: later + 5))
        let hits = try await retrieval.searchStates("skyscanner paris", profileID: "p1", now: later)
        #expect(hits.count == 1)
        #expect(hits.first?.state.capturedAt == t0 && hits.first?.state.lastSeenAt == later + 5)
    }

    @Test func incognitoIsRefused() async throws {
        let store = try storeWithProfile()
        await #expect(throws: PageMemoryError.privateProfile) {
            try await store.appendPageState(state(Self.flights, summary: "x", at: t0,
                                                  profileID: PageMemoryPolicy.privateProfileID))
        }
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        await #expect(throws: PageMemoryError.privateProfile) {
            try await retrieval.rememberState(profileID: PageMemoryPolicy.privateProfileID, spaceID: nil, url: url,
                                              title: "x", host: "x", summary: "x",
                                              fingerprint: PageMemoryStateFingerprint(text: "x"), capturedAt: t0)
        }
        #expect(try await store.pageStateCount() == 0)
    }

    // MARK: Threshold

    @Test func activeTimeThresholdCountsOnlyInViewTime() {
        var dwell = PageMemoryStateDwell()
        #expect(PageMemoryStatePolicy.activeThreshold == 4)
        dwell.sample(inView: true, at: t0)
        dwell.sample(inView: true, at: t0 + 2)
        #expect(!dwell.isDue)
        // Out of view for a minute: none of it counts.
        dwell.sample(inView: false, at: t0 + 3)
        dwell.sample(inView: false, at: t0 + 60)
        #expect(dwell.activeTime == 2)
        dwell.sample(inView: true, at: t0 + 62)
        #expect(!dwell.isDue)
        dwell.sample(inView: true, at: t0 + 64)
        #expect(dwell.activeTime == 4 && dwell.isDue)
        dwell.didCheck()
        #expect(!dwell.isDue)
        // A long gap between two in-view samples (a stall, a sleep) counts at most `maxSampleGap`.
        dwell.sample(inView: true, at: t0 + 3_600)
        #expect(dwell.activeTime == 4 + PageMemoryStateDwell.maxSampleGap)
        // Every 15 s of further in-view time is due again.
        var now = t0 + 3_600
        while dwell.activeTime < 4 + PageMemoryStatePolicy.recheckInterval {
            #expect(!dwell.isDue)
            now += 2
            dwell.sample(inView: true, at: now)
        }
        #expect(dwell.isDue)
        dwell.didCheck()
        // A same-document navigation is due at once.
        dwell.requestCheck()
        #expect(dwell.isDue)
    }

    @Test func sameDocumentNavigationBeforeTheThresholdWaitsForIt() {
        var dwell = PageMemoryStateDwell()
        dwell.sample(inView: true, at: t0)
        dwell.requestCheck()
        #expect(!dwell.isDue)
        dwell.sample(inView: true, at: t0 + 4)
        #expect(dwell.isDue)
    }

    // MARK: Retention and forgetting

    @Test func retentionAndCap() async throws {
        let store = try storeWithProfile()
        for minute in 0..<5 {
            let text = Self.flights.replacingOccurrences(of: "£445", with: "£\(400 + minute)")
            try await store.appendPageState(state(text, summary: "From £\(400 + minute).", at: t0 + Double(minute) * 60))
        }
        try await store.appendPageState(state("Gone space", summary: "x", at: t0 + 600, spaceID: "deleted",
                                              url: URL(string: "https://example.com/a")!))
        try await store.appendPageState(state("Gone profile", summary: "x", at: t0 + 600, profileID: "p-gone",
                                              spaceID: nil, url: URL(string: "https://example.com/b")!))
        // Last seen before the cutoff goes; a state seen again since stays.
        _ = try await store.touchPageState(profileID: "p1", url: url,
                                           fingerprint: PageMemoryStateFingerprint(
                                               text: Self.flights.replacingOccurrences(of: "£445", with: "£404")),
                                           at: t0 + 900)
        let deleted = try await store.purgePageStates(before: t0 + 90, maxPerProfile: 2)
        let left = try await store.pageStates(profileID: "p1", url: url)
        // t0 and t0+60 expired; of t0+120, t0+180, t0+240 (seen t0+900) the cap keeps the two seen last.
        #expect(left.map(\.summary) == ["From £404.", "From £403."])
        #expect(deleted == 5)
        #expect(try await store.pageStateCount() == 2)
        #expect(PageMemoryStatePolicy.maxStatesPerProfile == 50_000)
    }

    @Test func forgetPathsDeleteStates() async throws {
        let store = try storeWithProfile()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        func add(_ text: String, space: String, host: String) async throws {
            try await retrieval.rememberState(profileID: "p1", spaceID: space, url: URL(string: "https://\(host)/x")!,
                                              title: text, host: host, summary: text,
                                              fingerprint: PageMemoryStateFingerprint(text: text), capturedAt: t0)
        }
        try await add("home page", space: "s1", host: "home.example")
        try await add("work page", space: "s2", host: "work.example")
        try await add("bank page", space: "s1", host: "online.bank.example")

        try await retrieval.forget(spaceID: "s2")
        #expect(try await store.pageStateCount() == 2)
        // Never Remember: a host and its subdomains.
        try await retrieval.forgetStates(onHost: "bank.example")
        #expect(try await store.pageStates(profileID: "p1", url: URL(string: "https://online.bank.example/x")!).isEmpty)
        #expect(try await store.pageStateCount() == 1)

        // A state read before a forget isn't written after it.
        let before = await retrieval.forgetCount
        try await retrieval.forgetAll()
        #expect(try await store.pageStateCount() == 0)
        #expect(try await !retrieval.rememberState(profileID: "p1", spaceID: "s1", url: url, title: "Skyscanner",
                                                   host: "skyscanner.net", summary: "Late.",
                                                   fingerprint: PageMemoryStateFingerprint(text: Self.flights),
                                                   capturedAt: t0, unlessForgottenSince: before))
        #expect(try await store.pageStateCount() == 0)
    }

    // MARK: Ask

    @Test func retrievalReturnsStatesWithTheirTimes() async throws {
        let retrieval = PageMemoryRetrieval(store: try storeWithProfile(), embedder: FakeEmbedder())
        let morning = t0 + 9 * 3_600 // 2023-11-15 07:13:20 UTC
        for (offset, price) in [(0.0, 445), (2 * 3_600.0, 412)] {
            let text = Self.flights.replacingOccurrences(of: "£445", with: "£\(price)")
            try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: url, title: "Skyscanner: Dallas to Paris",
                                              host: "skyscanner.net", summary: "DFW→CDG nonstop from £\(price).",
                                              fingerprint: PageMemoryStateFingerprint(text: text),
                                              capturedAt: morning + offset)
        }
        let now = morning + 3 * 3_600
        let hits = try await retrieval.searchStates("cheapest price for paris this morning", profileID: "p1", now: now)
        #expect(Set(hits.map(\.state.summary)) == ["DFW→CDG nonstop from £445.", "DFW→CDG nonstop from £412."])
        #expect(try await retrieval.searchStates("paris", profileID: "p2", now: now).isEmpty)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let items = hits.map { hit in
            AskMemoryItem(source: .pageState, title: hit.state.title, host: hit.state.host, url: hit.state.url,
                          snippet: hit.state.summary, date: hit.state.capturedAt, until: hit.state.lastSeenAt)
        }
        var ledger = AskLedger()
        let output = AskToolOutput.memory(items, ledger: &ledger, now: now, calendar: utc)
        #expect(output.contains("\tstate\tSkyscanner: Dallas to Paris\tskyscanner.net\t"))
        #expect(output.contains("Seen 07:13 — DFW→CDG nonstop from £445."))
        #expect(output.contains("Seen 09:13 — DFW→CDG nonstop from £412."))

        // The grounding guard hears the states: their prices and times pass, a made-up price doesn't.
        #expect(AskGrounding.isGrounded("The cheapest you saw was £412, at 09:13.", in: [output]))
        #expect(!AskGrounding.isGrounded("The cheapest you saw was £399.", in: [output]))
    }

    @Test func seenLabelSpansAndOtherDays() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = t0 // Nov 14, 22:13
        #expect(AskToolOutput.seenLabel(from: now - 600, until: now - 590, now: now, calendar: utc) == "Seen 22:03")
        #expect(AskToolOutput.seenLabel(from: now - 3_600, until: now, now: now, calendar: utc) == "Seen 21:13–22:13")
        #expect(AskToolOutput.seenLabel(from: now - 86_400, until: nil, now: now, calendar: utc) == "Seen Nov 13, 22:13")
        #expect(AskToolOutput.seenLabel(from: now - 86_400, until: now, now: now, calendar: utc)
                == "Seen Nov 13, 22:13 to today 22:13")
    }

    @Test func extractiveStateSummaryKeepsTheNumbers() {
        let summary = PageMemoryExtractiveSummary.makeState(title: "Skyscanner", excerpt: Self.flights
            + "\n" + String(repeating: "Filler sentence about travel. ", count: 20)
            + "\nLate deal: Iberia via MAD, £398")
        #expect(summary.hasPrefix("Skyscanner. "))
        #expect(summary.contains("£445") && summary.contains("£512") && summary.contains("£398"))
        #expect(summary.count <= PageMemoryExtractiveSummary.stateLength)
    }
}
