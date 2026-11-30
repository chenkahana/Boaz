import Foundation
import GRDB
import Testing
@testable import BoazKit

@Suite("Page memory store")
struct PageMemoryTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func page(id: String = UUID().uuidString, profileID: String = "p1", spaceID: String? = nil,
                      url: String = "https://example.com/a", title: String = "A Page", text: String = "Some text",
                      capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
                      lastVisitedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> PageMemory {
        let url = URL(string: url)!
        return PageMemory(id: id, profileID: profileID, spaceID: spaceID, url: url, host: url.host ?? "",
                          title: title, text: text, contentHash: PageMemory.contentHash(text), language: nil,
                          vector: nil, capturedAt: capturedAt, lastVisitedAt: lastVisitedAt)
    }

    // MARK: T1

    @Test func defaultOffCapturesNothing() {
        #expect(PageMemoryPolicy.defaultEnabled == false)
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://example.com"), isPrivate: false, profileID: "p1",
            memoryEnabled: PageMemoryPolicy.defaultEnabled, aiFeaturesShown: true, excludedHosts: []) == false)
    }

    // MARK: T2

    @Test func privateNeverCaptured() async throws {
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://example.com"), isPrivate: true, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: []) == false)
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://example.com"), isPrivate: false, profileID: PageMemoryPolicy.privateProfileID,
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: []) == false)

        let store = try BoazStore.inMemory()
        await #expect(throws: PageMemoryError.privateProfile) {
            try await store.rememberPage(page(profileID: PageMemoryPolicy.privateProfileID))
        }
        #expect(try await store.pageMemoryCount() == 0)
    }

    // MARK: T3

    @Test func excludedHostAndNonHTTPSkipped() {
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://www.bank.com/login"), isPrivate: false, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: ["bank.com"]) == false)
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://bank.com"), isPrivate: false, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: ["bank.com"]) == false)
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://notbank.com"), isPrivate: false, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: ["bank.com"]) == true)

        for scheme in ["file:///Users/x", "chrome://settings", "about:blank"] {
            #expect(PageMemoryPolicy.shouldCapture(
                url: URL(string: scheme), isPrivate: false, profileID: "p1",
                memoryEnabled: true, aiFeaturesShown: true, excludedHosts: []) == false, "scheme \(scheme)")
        }
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://user:pass@example.com"), isPrivate: false, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: []) == false)
    }

    /// m5 (minor): a "Never remember" entry typed with a scheme, a trailing dot, a port, or as Unicode must still
    /// match `url.host`, which is always lowercased and punycode.
    @Test func excludedHostsAreNormalized() {
        for excluded in ["https://bank.com/", "bank.com.", "bank.com:443", "BANK.COM"] {
            #expect(PageMemoryPolicy.shouldCapture(
                url: URL(string: "https://bank.com/login"), isPrivate: false, profileID: "p1",
                memoryEnabled: true, aiFeaturesShown: true, excludedHosts: [excluded]) == false, "entry \(excluded)")
        }
        // The Unicode form of an IDN host normalizes to the same punycode `url.host` would report.
        #expect(PageMemoryPolicy.shouldCapture(
            url: URL(string: "https://xn--mnchen-3ya.de/path"), isPrivate: false, profileID: "p1",
            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: ["münchen.de"]) == false)
    }

    // MARK: T4

    @Test func upsertByProfileAndURL() async throws {
        let store = try BoazStore.inMemory()
        try await store.rememberPage(page(id: "m1", url: "https://example.com/a", lastVisitedAt: t0))
        try await store.rememberPage(page(id: "m2", url: "https://example.com/a",
                                          lastVisitedAt: t0.addingTimeInterval(60)))
        #expect(try await store.pageMemoryCount(profileID: "p1") == 1)
        let rows = try await store.pageMemory(ids: ["m1", "m2"])
        #expect(rows.count == 1)
        #expect(rows.first?.lastVisitedAt == t0.addingTimeInterval(60))

        try await store.rememberPage(page(id: "m3", profileID: "p2", url: "https://example.com/a"))
        #expect(try await store.pageMemoryCount() == 2)

        try await store.rememberPage(page(id: "m4", url: "https://example.com/a#section"))
        #expect(try await store.pageMemoryCount(profileID: "p1") == 1)
    }

    // MARK: T5

    @Test func retentionPurges() async throws {
        let store = try BoazStore.inMemory()
        try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        let space = try store.createSpace(title: "Work", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)

        try await store.rememberPage(page(id: "old", url: "https://example.com/old", lastVisitedAt: t0))
        try await store.rememberPage(page(id: "new", url: "https://example.com/new",
                                          lastVisitedAt: t0.addingTimeInterval(1_000_000)))
        try await store.rememberPage(page(id: "orphan", spaceID: "gone", url: "https://example.com/orphan",
                                          lastVisitedAt: t0.addingTimeInterval(1_000_000)))
        try await store.rememberPage(page(id: "spaced", spaceID: space.id, url: "https://example.com/spaced",
                                          lastVisitedAt: t0.addingTimeInterval(1_000_000)))

        let cutoff = t0.addingTimeInterval(500_000)
        let deleted = try await store.purgePageMemory(before: cutoff)
        #expect(deleted == 2) // old (age) + orphan (gone space)
        let remaining = Set(try await store.pageMemory(ids: ["old", "new", "orphan", "spaced"]).map(\.id))
        #expect(remaining == ["new", "spaced"])
    }

    @Test func retentionCapsOldestBeyondLimit() async throws {
        let store = try BoazStore.inMemory()
        try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        for i in 0..<(PageMemoryPolicy.maxPagesPerProfile + 5) {
            try await store.rememberPage(page(id: "p\(i)", url: "https://example.com/\(i)",
                                              lastVisitedAt: t0.addingTimeInterval(Double(i))))
        }
        _ = try await store.purgePageMemory(before: t0.addingTimeInterval(-1))
        #expect(try await store.pageMemoryCount(profileID: "p1") == PageMemoryPolicy.maxPagesPerProfile)
        // The oldest five (lowest lastVisitedAt) are the ones dropped.
        let remainingIDs = Set(try await store.pageMemory(ids: (0..<5).map { "p\($0)" }).map(\.id))
        #expect(remainingIDs.isEmpty)
    }

    /// M4 (minor): `deleteSpace` soft-deletes the profile along with its last space, so rows with `spaceID == nil`
    /// for that profile would otherwise never be purged by the space-gone check alone.
    @Test func retentionPurgesRowsOfDeletedProfile() async throws {
        let store = try BoazStore.inMemory()
        try store.save([
            Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0),
            Profile(id: "p2", name: "Gone", isDefault: false, modifiedAt: t0, deletedAt: t0),
        ])
        try await store.rememberPage(page(id: "live", profileID: "p1", spaceID: nil,
                                          url: "https://example.com/live", lastVisitedAt: t0))
        try await store.rememberPage(page(id: "deletedProfile", profileID: "p2", spaceID: nil,
                                          url: "https://example.com/gone", lastVisitedAt: t0))

        let deleted = try await store.purgePageMemory(before: t0.addingTimeInterval(-1))
        #expect(deleted == 1)
        let remaining = Set(try await store.pageMemory(ids: ["live", "deletedProfile"]).map(\.id))
        #expect(remaining == ["live"])
    }

    // MARK: T6

    @Test func wipeRemovesEverything() async throws {
        let store = try BoazStore.inMemory()
        try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        let space = try store.createSpace(title: "Work", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        try store.save([SidebarItem(id: "tab1", spaceID: space.id, profileID: "p1",
                                    parentID: try #require(store.sidebar().container(.pinned, in: space.id)).id,
                                    kind: .tab, title: "Tab", url: URL(string: "https://example.com"), position: 0,
                                    modifiedAt: t0)])
        store.recordVisit(profileID: "p1", url: URL(string: "https://example.com")!, title: "Example", at: t0)
        await store.waitForQueuedWrites()

        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.remember(profileID: "p1", spaceID: space.id, url: URL(string: "https://example.com/a")!,
                                     title: "A", host: "example.com", text: "hello world", at: t0)

        let historyCountBefore = try await store.history().count
        let sidebarCountBefore = try store.sidebar().items.count
        let spaceCountBefore = try store.sidebar().spaces.count

        // Through the actor, not `store.forgetAllPageMemory()` directly, so the vector cache is cleared too
        // (m3): a wipe that only reaches the store would leave `retrieval`'s cache stale.
        try await retrieval.forgetAll()

        #expect(try await store.pageMemoryCount() == 0)
        #expect(try await store.pageMemoryVectors(profileID: "p1", language: "en").isEmpty)
        #expect(try await retrieval.search("hello", profileID: "p1", preferSpaceID: nil).isEmpty)
        #expect(try await store.history().count == historyCountBefore)
        #expect(try store.sidebar().items.count == sidebarCountBefore)
        #expect(try store.sidebar().spaces.count == spaceCountBefore)
    }

    // MARK: T7

    @Test func forgetSpaceOnlyThatSpace() async throws {
        let store = try BoazStore.inMemory()
        try await store.rememberPage(page(id: "s1", spaceID: "spaceA", url: "https://example.com/1"))
        try await store.rememberPage(page(id: "s2", spaceID: "spaceB", url: "https://example.com/2"))
        try await store.rememberPage(page(id: "s3", spaceID: nil, url: "https://example.com/3"))

        try await store.forgetPageMemory(spaceID: "spaceA")

        let remaining = Set(try await store.pageMemory(ids: ["s1", "s2", "s3"]).map(\.id))
        #expect(remaining == ["s2", "s3"])
    }

    // MARK: T8

    @Test func neverQueuedForSync() async throws {
        let store = try BoazStore.inMemory()
        try await store.rememberPage(page(id: "m1", url: "https://example.com/a"))
        #expect(try store.pendingSyncChanges().isEmpty)
    }

    // MARK: M1

    /// `capturedAt` must move forward on every re-extraction, the unchanged-hash path included, or the 24 h
    /// recapture gate only ever works for 24 h after the very first capture. The unchanged-hash path must also
    /// carry `spaceID` and `title` forward, or a page moved to another space stays tagged with the old one.
    @Test func capturedAtRefreshesOnEachReExtraction() async throws {
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        let url = URL(string: "https://example.com/daily")!

        try await retrieval.remember(profileID: "p1", spaceID: "spaceA", url: url, title: "Daily Page",
                                     host: "example.com", text: "Same content every day.", at: t0)
        #expect(try await store.pageMemoryCapturedAt(profileID: "p1", url: url) == t0)

        // Unchanged text, re-extracted after the 24 h gate elapsed (25 h later), and the page moved to another
        // space and renamed.
        let after25h = t0.addingTimeInterval(25 * 3_600)
        try await retrieval.remember(profileID: "p1", spaceID: "spaceB", url: url, title: "Daily Page (renamed)",
                                     host: "example.com", text: "Same content every day.", at: after25h)

        #expect(try await store.pageMemoryCapturedAt(profileID: "p1", url: url) == after25h)
        let refreshed = try await store.pageMemoryRow(profileID: "p1", url: url)
        #expect(refreshed?.spaceID == "spaceB")
        #expect(refreshed?.title == "Daily Page (renamed)")
        #expect(refreshed?.lastVisitedAt == after25h)

        // A real re-extraction (changed text) must also set `capturedAt` to this visit's date, not keep the
        // original first-capture date.
        let after50h = t0.addingTimeInterval(50 * 3_600)
        try await retrieval.remember(profileID: "p1", spaceID: "spaceB", url: url, title: "Daily Page (updated)",
                                     host: "example.com", text: "Completely different content now.", at: after50h)
        #expect(try await store.pageMemoryCapturedAt(profileID: "p1", url: url) == after50h)
    }
}

/// A deterministic fake embedder for tests that need an embedding path without NaturalLanguage: hash-bucketed bag
/// of words, 8 dimensions.
///
/// The bucket hash is a fixed polynomial over UTF-8 bytes, not `String.hashValue` (Swift randomizes that per
/// process for hash-flooding resistance), so cosine ranking is pinned the same way on every run and every test
/// machine, matching this type's doc comment.
struct FakeEmbedder: SentenceEmbedder {
    var languageOverride: (@Sendable (String) -> String?)? = nil

    func embed(_ text: String) -> (language: String, vector: [Float])? {
        if let languageOverride, languageOverride(text) == nil { return nil }
        let dimension = 8
        var vector = [Float](repeating: 0, count: dimension)
        let words = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        for word in words {
            vector[Self.stableBucket(word, dimension: dimension)] += 1
        }
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return nil }
        return (language: "en", vector: vector.map { $0 / norm })
    }

    /// A stable (non-randomized) djb2-style hash over UTF-8 bytes, reduced into `dimension` buckets.
    private static func stableBucket(_ word: String, dimension: Int) -> Int {
        var hash: UInt64 = 5381
        for byte in word.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return Int(hash % UInt64(dimension))
    }
}
