import Foundation
import GRDB
import Testing
@testable import BoazKit

@Suite("Multilingual Page Memory migration")
struct PageMemorySemanticBackfillTests {
    private struct FixtureModel: PageMemorySemanticEmbedding {
        var version = "fixture-v1"
        let dimensions = 2

        func confidence(forCosine cosine: Float) -> Double { cosine > 0.9 ? Double(cosine) : 0 }

        func embed(_ text: String, as input: PageMemorySemanticInput) throws -> [Float]? {
            if text.contains("טיול") { return [1, 0] }
            if text.contains("travel") { return [1, 0] }
            return nil
        }
    }

    @Test func populatedStoreMigratesPageAndStateWithoutReplacingLegacyData() async throws {
        let queue = try DatabaseQueue()
        try BoazStore.migrator.migrate(queue, upTo: "v15-page-summary-entries")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let pageURL = try #require(URL(string: "https://example.test/trip"))
        let stateURL = try #require(URL(string: "https://example.test/state"))
        let oldVector = PageMemoryRetrieval.encode([0, 1])
        let page = PageMemory(id: "page-a", profileID: "p1", spaceID: "space", url: pageURL, host: "example.test",
                              title: "טיול", text: "לאן כדאי להגיע", contentHash: "fixture", language: "en",
                              vector: oldVector, summary: "existing summary", capturedAt: time, lastVisitedAt: time)
        let state = PageMemoryState(profileID: "p1", spaceID: "space", url: stateURL, host: "example.test",
                                    title: "travel", summary: "where to go",
                                    fingerprint: PageMemoryStateFingerprint(text: "where to go"), language: "en",
                                    vector: oldVector, capturedAt: time)
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO pageMemory (id, profileID, spaceID, url, host, title, text, contentHash, language,
                    vector, summary, capturedAt, lastVisitedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [page.id, page.profileID, page.spaceID, page.url.absoluteString, page.host,
                    page.title, page.text, page.contentHash, page.language, page.vector, page.summary, time, time])
            try db.execute(sql: """
                INSERT INTO pageMemoryState (id, profileID, spaceID, url, host, title, summary, contentHash,
                    factHash, wordSignature, language, vector, capturedAt, lastSeenAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [state.id, state.profileID, state.spaceID, state.url.absoluteString, state.host,
                    state.title, state.summary, state.contentHash, state.factHash, state.wordSignature,
                    state.language, state.vector, time, time])
        }
        let store = try BoazStore(writer: queue)
        #expect(try await store.pageMemoryRow(profileID: "p1", url: pageURL)?.semanticVector == nil)
        let migrator = PageMemorySemanticBackfill(store: store, model: FixtureModel())
        let cursor = try #require(try await migrator.batch(limit: 1))
        #expect(try await migrator.batch(after: cursor, limit: 1) == nil)

        let newPage = try #require(try await store.pageMemoryRow(profileID: "p1", url: pageURL))
        let newState = try #require(try await store.latestPageState(profileID: "p1", url: stateURL))
        #expect(newPage.semanticVersion == "fixture-v1")
        #expect(newState.semanticVersion == "fixture-v1")
        #expect(newPage.semanticVector == PageMemoryRetrieval.encode([1, 0]))
        #expect(newState.semanticVector == newPage.semanticVector)
        #expect(newPage.vector == oldVector && newState.vector == oldVector)
        #expect(newPage.summary == page.summary && newPage.text == page.text)
        #expect(newPage.capturedAt == time && newState.capturedAt == time)
        #expect(try await migrator.batch() == nil)

        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(languageOverride: { _ in nil }),
                                            semanticEmbedder: FixtureModel())
        let pages = try await retrieval.search("travel", profileID: "p1", preferSpaceID: nil, now: time)
        let states = try await retrieval.searchStates("טיול", profileID: "p1", now: time)
        #expect(pages.first?.page.id == page.id)
        #expect(states.first?.state.id == state.id)
        #expect(pages.first?.page.semanticVector == nil && states.first?.state.semanticVector == nil)
        #expect(try await retrieval.search("travel", profileID: "p2", preferSpaceID: nil, now: time).isEmpty)
        #expect(try await retrieval.searchStates("unrelated", profileID: "p1", now: time).isEmpty)

        _ = try await PageMemorySemanticBackfill(store: store, model: FixtureModel(version: "fixture-v2")).batch()
        #expect(try await store.pageMemoryRow(profileID: "p1", url: pageURL)?.semanticVersion == "fixture-v2")
    }
}
