import Foundation
import GRDB
import Testing
@testable import BoazKit

@Suite("Page memory")
struct PageMemoryTests {
    /// Maps known words onto fixed axes so "meaning" is predictable: cooking words point one way, travel words another.
    struct FakeEmbedder: TextEmbedder {
        func embed(_ text: String) -> [Float]? {
            let t = text.lowercased()
            let cooking = ["recipe", "pasta", "dinner"].filter { t.contains($0) }.count
            let travel = ["flight", "hotel", "trip"].filter { t.contains($0) }.count
            if cooking == 0, travel == 0 { return nil }
            return [Float(cooking), Float(travel)]
        }
    }
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private func url(_ s: String) -> URL { URL(string: s)! }

    @Test func policyIsOffByDefaultAndSkipsPrivateAndNonWebPages() {
        let off = PageMemoryPolicy()
        #expect(!off.allowsCapture(of: url("https://example.com"), isPrivate: false))
        let on = PageMemoryPolicy(isEnabled: true, excludedHosts: ["bank.com"])
        #expect(on.allowsCapture(of: url("https://example.com/a"), isPrivate: false))
        #expect(!on.allowsCapture(of: url("https://example.com/a"), isPrivate: true))
        #expect(!on.allowsCapture(of: url("file:///tmp/a.html"), isPrivate: false))
        #expect(!on.allowsCapture(of: url("https://www.bank.com/login"), isPrivate: false))
        #expect(on.allowsCapture(of: url("https://notbank.com"), isPrivate: false))
    }

    @Test func excerptIsTrimmedAndAPageIsOneRowWhateverTheFragment() throws {
        let store = try BoazStore.inMemory()
        let long = String(repeating: "word ", count: 2_000)
        try store.rememberPage(spaceID: "s", url: url("https://a.com/x#top"), title: "A", text: long, embedder: nil, at: t0)
        try store.rememberPage(spaceID: "s", url: url("https://a.com/x#end"), title: "A", text: "short", embedder: nil, at: t0)
        #expect(try store.pageMemoryCount() == 1)
        #expect(PageMemory.excerpt(of: long).count <= PageMemory.maxExcerptCharacters)
        #expect(try !store.rememberPage(spaceID: "s", url: url("https://a.com/empty"), title: "E", text: "  \n ", embedder: nil))
    }

    @Test func searchFindsByMeaningNotWords() throws {
        let store = try BoazStore.inMemory()
        let e = FakeEmbedder()
        try store.rememberPage(spaceID: "s", url: url("https://a.com/1"), title: "Weeknight dinner", text: "an easy pasta recipe", embedder: e, at: t0)
        try store.rememberPage(spaceID: "s", url: url("https://a.com/2"), title: "Lisbon", text: "flight and hotel for the trip", embedder: e, at: t0)
        let hits = try store.searchPageMemory("recipe", spaceID: "s", embedder: e)
        #expect(hits.first?.memory.title == "Weeknight dinner")
        #expect(hits.first!.score > hits.last!.score)
    }

    @Test func searchStaysInItsSpace() throws {
        let store = try BoazStore.inMemory()
        try store.rememberPage(spaceID: "work", url: url("https://a.com/1"), title: "Quarterly plan", text: "roadmap", embedder: nil, at: t0)
        #expect(try store.searchPageMemory("roadmap", spaceID: "home", embedder: nil).isEmpty)
        #expect(try store.searchPageMemory("roadmap", spaceID: "work", embedder: nil).count == 1)
    }

    @Test func keywordFallbackWorksWithoutAnEmbedder() throws {
        let store = try BoazStore.inMemory()
        try store.rememberPage(spaceID: "s", url: url("https://a.com/1"), title: "Swift concurrency", text: "actors and tasks", embedder: nil, at: t0)
        try store.rememberPage(spaceID: "s", url: url("https://a.com/2"), title: "Gardening", text: "tomatoes", embedder: nil, at: t0)
        let hits = try store.searchPageMemory("swift actors", spaceID: "s", embedder: nil)
        #expect(hits.map(\.memory.title) == ["Swift concurrency"])
    }

    @Test func wipeAndRetention() throws {
        let store = try BoazStore.inMemory()
        try store.rememberPage(spaceID: "a", url: url("https://a.com/1"), title: "Old", text: "old text", embedder: nil, at: t0)
        try store.rememberPage(spaceID: "a", url: url("https://a.com/2"), title: "New", text: "new text", embedder: nil, at: t0.addingTimeInterval(86_400 * 40))
        try store.rememberPage(spaceID: "b", url: url("https://b.com/1"), title: "B", text: "b text", embedder: nil, at: t0)
        #expect(try store.prunePageMemory(olderThan: t0.addingTimeInterval(86_400 * 30)) == 2)
        #expect(try store.pageMemoryCount() == 1)
        try store.rememberPage(spaceID: "b", url: url("https://b.com/1"), title: "B", text: "b text", embedder: nil, at: t0)
        #expect(try store.wipePageMemory(spaceID: "b") == 1)
        #expect(try store.pageMemoryCount() == 1)
        #expect(try store.wipePageMemory() == 1)
        #expect(try store.pageMemoryCount() == 0)
    }

    @Test func memoryIsNeverQueuedForSync() throws {
        let store = try BoazStore.inMemory()
        try store.rememberPage(spaceID: "s", url: url("https://a.com/1"), title: "A", text: "text", embedder: nil, at: t0)
        let queued = try store.writer.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM syncPending WHERE recordType LIKE '%emory%'") ?? -1 }
        #expect(queued == 0)
    }

    @Test func vectorRoundTrips() {
        let m = PageMemory(spaceID: "s", url: url("https://a.com"), title: "t", text: "x", embedding: [0.5, -1, 2])
        #expect(m.vector == [0.5, -1, 2])
    }
}
