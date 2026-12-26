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

    /// History deleted in Chromium: named pages, a range (whole, or of some pages), or everything; one profile's only.
    @Test func deletedHistoryIsForgottenWithItsPages() async throws {
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(languageOverride: { _ in nil }))
        func pages(_ profileID: String) async throws -> [String] {
            let visited = try await store.recentHistory(profileID: profileID).map(\.url.lastPathComponent).sorted()
            let remembered = try await retrieval.search("harbour", profileID: profileID, preferSpaceID: nil, limit: 20, now: t0)
                .map(\.page.url.lastPathComponent).sorted()
            #expect(visited == remembered)
            return visited
        }
        for (hour, page) in ["a", "b", "c", "d", "e"].enumerated() {
            for profileID in ["p1", "p2"] {
                let url = URL(string: "https://example.com/\(page)?q=x|y#part")!, date = t0.addingTimeInterval(Double(hour) * 3600)
                store.recordVisit(profileID: profileID, url: url, title: page, at: date)
                try await retrieval.remember(profileID: profileID, spaceID: nil, url: url, title: page, host: "example.com",
                                             text: "The harbour at noon, page \(page).", at: date)
            }
        }
        #expect(try await pages("p1") == ["a", "b", "c", "d", "e"])
        try await retrieval.forget(HistoryDeletion(profileID: "p1", urls: ["https://example.com/a?q=x|y#part"]))
        #expect(try await pages("p1") == ["b", "c", "d", "e"])
        let twoHours = t0.addingTimeInterval(3600)..<t0.addingTimeInterval(3 * 3600)
        try await retrieval.forget(HistoryDeletion(profileID: "p1", range: twoHours, rangeURLs: ["https://example.com/c?q=x|y#part"]))
        #expect(try await pages("p1") == ["b", "d", "e"])
        let sinceD = t0.addingTimeInterval(3 * 3600)..<Date(timeIntervalSince1970: .infinity)
        try await retrieval.forget(HistoryDeletion(profileID: "p1", range: sinceD))
        #expect(try await pages("p1") == ["b"])
        let always = Date(timeIntervalSince1970: -.infinity)..<Date(timeIntervalSince1970: .infinity)
        try await retrieval.forget(HistoryDeletion(profileID: "p1", range: always))
        #expect(try await pages("p1").isEmpty)
        #expect(try await pages("p2") == ["a", "b", "c", "d", "e"])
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

    /// The snippet is the passage holding most of the question's words, not the first place one of them shows up.
    @Test func snippetIsTheBestMatchingPassage() async throws {
        let retrieval = try retrievalWithoutEmbedding()
        let lead = "Hotel Navigli Milano. Thank you for booking with us, your hotel stay is confirmed. "
        let filler = String(repeating: "The breakfast room on the ground floor serves local pastries. ", count: 12)
        let text = lead + filler + "Check-in time: from 15:00. Check-out time: until 11:00. " + filler
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://hotel.example/booking")!,
                                     title: "Hotel Navigli Milano — your booking", host: "hotel.example", text: text,
                                     at: t0)

        let hits = try await retrieval.search("what was the hotel's check-in time", profileID: "p1",
                                              preferSpaceID: nil, now: t0)
        let snippet = try #require(hits.first?.snippet)
        #expect(snippet.contains("Check-in time: from 15:00"))
        #expect(snippet.count <= PageMemoryRetrieval.snippetLength + 20)
    }

    /// A follow-up reads the page an earlier answer named, at the passage its words point to.
    @Test func passageOfANamedPage() async throws {
        let retrieval = try retrievalWithoutEmbedding()
        let url = URL(string: "https://recipes.example/red-lentil-soup")!
        let filler = String(repeating: "This soup is cozy, bright and easy to make on a weeknight. ", count: 12)
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: url, title: "Red Lentil Soup Recipe",
                                     host: "recipes.example",
                                     text: filler + "Ingredients: red lentils, onion, garlic, carrot, cumin. " + filler,
                                     at: t0)

        let passage = try #require(try await retrieval.passage(of: url, profileID: "p1", query: "what are its ingredients?"))
        #expect(passage.contains("Ingredients: red lentils"))
        #expect(try await retrieval.passage(of: url, profileID: "p2", query: "ingredients") == nil)
        #expect(try await retrieval.passage(of: URL(string: "https://other.example/")!, profileID: "p1",
                                            query: "ingredients") == nil)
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

    /// The LIKE prefilter and the keyword score both look at `summary`, not just `title`/`url`/`text`: a fact the
    /// model's summary captured but the stored excerpt doesn't happen to repeat in these words is still found.
    @Test func keywordFallbackMatchesSummaryText() async throws {
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(languageOverride: { _ in nil }))
        let url = URL(string: "https://hotel.example/booking")!
        let text = "Reservation details attached below."
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: url, title: "Booking Confirmation",
                                     host: "hotel.example", text: text, at: t0)
        try await store.setPageMemorySummary(profileID: "p1", url: url, contentHash: PageMemory.contentHash(text),
                                             summary: "Hotel Principe di Savoia, check-in at 15:00.")

        let hits = try await retrieval.search("what time is check-in", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(hits.first?.page.url == url)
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

    // MARK: M2

    /// Hand-picked vectors so the cosine math is exact, not merely "ranks higher/lower": a `QUERY_VECTOR` for the
    /// query, a `NOISE_VECTOR` (cos 0.95 to the query) for 55 filler pages, and a `TARGET_VECTOR` (cos 0.3) for
    /// the one page the LIKE prefilter actually finds. With 55 pages scored above it, the target ranks outside
    /// the cosine top 50 (`PinnedEmbedder` also proves the top 50 is a *vector* cut: the `pageMemory(ids:)`
    /// backfill only ever needs to run for the 55 pages the LIKE prefilter never touched).
    private struct PinnedEmbedder: SentenceEmbedder {
        func embed(_ text: String) -> (language: String, vector: [Float])? {
            if text.contains("pinnedquery") { return (language: "en", vector: [1, 0]) }
            if text.contains("pinnednoise") { return (language: "en", vector: [0.95, Float((1 - 0.95 * 0.95).squareRoot())]) }
            if text.contains("pinnedtarget") { return (language: "en", vector: [0.3, Float((1 - 0.3 * 0.3).squareRoot())]) }
            return nil
        }
    }

    @Test func cosineAppliesToCandidatesOutsideTop50() async throws {
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: PinnedEmbedder())

        for i in 0..<55 {
            try await retrieval.remember(profileID: "p1", spaceID: nil,
                                         url: URL(string: "https://noise.example/\(i)")!,
                                         title: "pinnednoise filler \(i)", host: "noise.example",
                                         text: "Nothing to do with the query.", at: t0)
        }
        // Found only by the LIKE prefilter (it mentions "raretarget"), aged out so recency is negligible: with
        // cosine wrongly forced to 0 for anything outside the top 50, its score falls under the 0.15 cutoff and
        // it's dropped entirely. With the real cosine (0.3) included, it clears the cutoff.
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://target.example/page")!,
                                     title: "pinnedtarget subject", host: "target.example",
                                     text: "A note that happens to mention raretarget exactly once.",
                                     at: t0.addingTimeInterval(-400 * 86_400))

        let hits = try await retrieval.search("pinnedquery raretarget", profileID: "p1", preferSpaceID: nil,
                                              limit: 60, now: t0)
        let target = hits.first { $0.page.url.absoluteString == "https://target.example/page" }
        #expect(target != nil, "the LIKE-only candidate outside the cosine top 50 was dropped")
        if let target {
            // 0.55·0.3 + 0.45·(1/6) + ~0 recency ≈ 0.24. Forced to 0 cosine it would be ~0.075 and never appear.
            #expect(target.score > 0.2 && target.score < 0.3, "score \(target.score) doesn't reflect real cosine")
        }
    }

    // MARK: m1

    /// The query's language embeds (a vector exists for it), but there are no *stored* vectors in that language —
    /// the fixture page only ever embedded under `"other"`, as happens when `NLLanguageRecognizer` misdetects a
    /// short query's language. Scoring must fall back to keyword-only, the same as a query with no embedding at
    /// all, rather than scoring every candidate's cosine as 0 and dropping weak-but-real keyword hits.
    private struct LanguageMismatchEmbedder: SentenceEmbedder {
        func embed(_ text: String) -> (language: String, vector: [Float])? {
            if text == "milan flight" { return (language: "it", vector: [1, 0]) }
            return (language: "other", vector: [1, 0])
        }
    }

    @Test func queryLanguageWithNoStoredVectorsFallsBackToKeyword() async throws {
        let retrieval = PageMemoryRetrieval(store: try BoazStore.inMemory(), embedder: LanguageMismatchEmbedder())
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://a.example/milan")!,
                                     title: "Flight to Milan", host: "a.example",
                                     text: "Booking confirmation for the Milan flight.", at: t0)

        let hits = try await retrieval.search("milan flight", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(hits.first?.page.url.absoluteString == "https://a.example/milan")
    }

    // MARK: m2

    /// Always embeds to the same vector, so cosine between the query and any remembered page is exactly 1 and
    /// independent of either one's words.
    private struct ConstantEmbedder: SentenceEmbedder {
        func embed(_ text: String) -> (language: String, vector: [Float])? { (language: "en", vector: [1, 0]) }
    }

    /// Actor reentrancy: `search` awaits a store read inside `vectors(profileID:language:)`, during which
    /// `remember` can run to completion and invalidate that very key. If the invalidation were a no-op (the bug),
    /// `search` would go on to cache the pre-write snapshot it already had in hand, and the new page would never
    /// get a cosine score until some *later* invalidation happened to come along.
    ///
    /// The query shares no word with the remembered page, so the LIKE prefilter alone can never surface it —
    /// with `ConstantEmbedder` the only way it can appear is through a fresh read of the vector cache.
    @Test func cacheReflectsPageRememberedAfterAnEarlierSearch() async throws {
        let retrieval = PageMemoryRetrieval(store: try BoazStore.inMemory(), embedder: ConstantEmbedder())
        // Populates the (p1, en) vector cache with an empty list — nothing is stored yet.
        let before = try await retrieval.search("wombatzephyr", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(before.isEmpty)

        try await retrieval.remember(profileID: "p1", spaceID: nil, url: URL(string: "https://a.example/unrelated")!,
                                     title: "Totally unrelated subject", host: "a.example",
                                     text: "Nothing like the query here.", at: t0)

        let after = try await retrieval.search("wombatzephyr", profileID: "p1", preferSpaceID: nil, now: t0)
        #expect(after.contains { $0.page.url.absoluteString == "https://a.example/unrelated" })
    }
}
