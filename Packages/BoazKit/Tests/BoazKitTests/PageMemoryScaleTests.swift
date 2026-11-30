import Foundation
import GRDB
import Testing
@testable import BoazKit

/// Checks that `PageMemoryRetrieval.search` stays fast at `PageMemoryPolicy.maxPagesPerProfile` (90 days of heavy
/// browsing across all of a profile's spaces can reach it). Rows are inserted directly with synthetic 512-float
/// vectors (NLEmbedding's dimension), skipping the real embedder, so this isolates the cosine-scoring cost from
/// embedding cost.
@Suite("Page memory at scale")
struct PageMemoryScaleTests {
    @Test func searchStaysFastAtMaxPagesPerProfile() async throws {
        let store = try BoazStore.inMemory()
        let profileID = "p1"
        let count = PageMemoryPolicy.maxPagesPerProfile
        let dimension = 512
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        try await store.writer.write { db in
            for i in 0..<count {
                var vector = [Float](repeating: 0, count: dimension)
                vector[i % dimension] = 1
                vector[(i * 7 + 3) % dimension] = 0.5
                let page = PageMemory(
                    id: "v\(i)", profileID: profileID, spaceID: nil,
                    url: URL(string: "https://example.com/page\(i)")!, host: "example.com",
                    title: "Page \(i) about topic \(i % 50)", text: "Some filler text about topic \(i % 50).",
                    contentHash: "hash\(i)", language: "en", vector: PageMemoryRetrieval.encode(vector),
                    capturedAt: t0, lastVisitedAt: t0.addingTimeInterval(Double(i)))
                try page.insert(db)
            }
        }

        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        let start = ContinuousClock.now
        let hits = try await retrieval.search("topic 25", profileID: profileID, preferSpaceID: nil,
                                              now: t0.addingTimeInterval(Double(count)))
        let elapsed = start.duration(to: .now)
        print("PageMemoryRetrieval.search over \(count) vectors (dimension \(dimension)) took \(elapsed)")

        #expect(!hits.isEmpty)
        // Generous bound for an interactive search; measured ~0.2s on a development Mac. The cosine pass scores
        // every stored vector for the query's language (no index), so this is the number to watch if
        // `maxPagesPerProfile` grows again: past this, prefilter by keyword/recency before scoring rather than
        // adding a vector index.
        #expect(elapsed < .seconds(2))
    }
}
