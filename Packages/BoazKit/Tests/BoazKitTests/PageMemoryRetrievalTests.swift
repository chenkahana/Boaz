import Foundation
import NaturalLanguage
import Testing
@testable import BoazKit

@Suite("Page memory retrieval ranking")
struct PageMemoryRetrievalTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// Embedding disabled: isolates the keyword + recency + space-boost terms of the ranking formula.
    private func retrievalWithoutEmbedding() throws -> PageMemoryRetrieval {
        PageMemoryRetrieval(store: try BoazStore.inMemory(), embedder: FakeEmbedder(languageOverride: { _ in nil }))
    }

    // MARK: T9

    @Test func titleHitOutranksTextOnlyHit() async throws {
        let retrieval = try retrievalWithoutEmbedding()
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://a.example/milan-title")!,
                                     title: "Flight to Milan", host: "a.example",
                                     text: "Booking confirmation details for your upcoming trip.", at: t0)
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://b.example/other")!,
                                     title: "Random Article", host: "b.example",
                                     text: "This article happens to mention milan once in passing.", at: t0)

        let hits = try await retrieval.search("milan", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(hits.first?.page.title == "Flight to Milan")
    }

    @Test func recencyBreaksTies() async throws {
        let retrieval = try retrievalWithoutEmbedding()
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://a.example/old")!,
                                     title: "Lentil Recipe", host: "a.example", text: "A recipe with lentils.",
                                     at: t0.addingTimeInterval(-10 * 86_400))
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://b.example/new")!,
                                     title: "Lentil Recipe", host: "b.example", text: "A recipe with lentils.",
                                     at: t0)

        let hits = try await retrieval.search("lentil recipe", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(hits.first?.page.url.absoluteString == "https://b.example/new")
    }

    @Test func currentSpaceBoostApplies() async throws {
        let retrieval = try retrievalWithoutEmbedding()
        try await retrieval.remember(profileID: "p1", spaceID: "spaceA", url: URL(string: "https://a.example/x")!,
                                     title: "Github PR about sync", host: "a.example", text: "Pull request discussion.",
                                     at: t0)
        try await retrieval.remember(profileID: "p1", spaceID: "spaceB", url: URL(string: "https://b.example/x")!,
                                     title: "Github PR about sync", host: "b.example", text: "Pull request discussion.",
                                     at: t0)

        let hits = try await retrieval.search("github pr sync", profileID: "p1", preferSpaceID: "spaceA", now: t0)
        #expect(hits.first?.page.spaceID == "spaceA")
    }

    /// A query with no embedding (the fake embedder returns nil only for this query, as NLEmbedding does for
    /// Hebrew) still ranks by keyword, even though the stored pages themselves have vectors.
    @Test func queryWithNoEmbeddingStillRanksByKeyword() async throws {
        let embedder = FakeEmbedder(languageOverride: { $0.contains("NOEMBED") ? nil : "en" })
        let retrieval = PageMemoryRetrieval(store: try BoazStore.inMemory(), embedder: embedder)
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://a.example/hebrew")!,
                                     title: "שלום עולם", host: "a.example", text: "Hebrew title page about cooking.",
                                     at: t0)
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://b.example/unrelated")!,
                                     title: "Something else entirely", host: "b.example", text: "Nothing to do with it.",
                                     at: t0)

        let hits = try await retrieval.search("שלום NOEMBED", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(hits.first?.page.url.absoluteString == "https://a.example/hebrew")
    }

    // MARK: T10

    private static func recall(embedder: any SentenceEmbedder) async throws -> Double {
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: embedder)
        for page in PageMemoryFixtures.pages {
            try await retrieval.remember(profileID: PageMemoryFixtures.profileID, spaceID: page.spaceID,
                                         url: page.url, title: page.title, host: page.host, text: page.text,
                                         at: PageMemoryFixtures.t0)
        }
        let expectedURLs = Dictionary(uniqueKeysWithValues: PageMemoryFixtures.pages.map { ($0.id, $0.url) })
        var hits = 0
        for query in PageMemoryFixtures.queries {
            let results = try await retrieval.search(query.query, profileID: PageMemoryFixtures.profileID,
                                                      preferSpaceID: nil, limit: 5, now: PageMemoryFixtures.t0)
            if let expectedURL = expectedURLs[query.expectedID], results.contains(where: { $0.page.url == expectedURL }) {
                hits += 1
            }
        }
        return Double(hits) / Double(PageMemoryFixtures.queries.count)
    }

    @Test(.enabled(if: NLEmbedding.sentenceEmbedding(for: .english) != nil))
    func recallAtFiveFixture() async throws {
        let recall = try await Self.recall(embedder: NLSentenceEmbedder())
        #expect(recall >= 0.8, "Recall@5 was \(recall)")
    }

    /// Runs unguarded, with no embedding at all, so CI always exercises the fixture even when the on-device
    /// sentence model isn't available.
    @Test func recallAtFiveFixtureKeywordOnly() async throws {
        let recall = try await Self.recall(embedder: FakeEmbedder(languageOverride: { _ in nil }))
        #expect(recall >= 0.6, "Keyword-only Recall@5 was \(recall)")
    }
}
