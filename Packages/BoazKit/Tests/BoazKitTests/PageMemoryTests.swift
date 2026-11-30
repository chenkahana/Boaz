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

        try await store.forgetAllPageMemory()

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
}

/// A deterministic fake embedder for tests that need an embedding path without NaturalLanguage: hash-bucketed bag
/// of words, 8 dimensions.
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
            let bucket = abs(word.hashValue) % dimension
            vector[bucket] += 1
        }
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return nil }
        return (language: "en", vector: vector.map { $0 / norm })
    }
}
