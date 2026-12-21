import BoazKit
import Foundation
import XCTest

final class HebrewSimulatorProof: XCTestCase {
    private struct NoLegacyEmbedding: SentenceEmbedder {
        func embed(_ text: String) -> (language: String, vector: [Float])? { nil }
    }

    @MainActor
    func testExactOptionalArchiveFromColdInstallThroughOfflineBilingualRetrieval() async throws {
        let archive = try XCTUnwrap(Bundle.module.url(forResource: "boaz-hebrew-search-minilm-v1", withExtension: "zip",
                                                          subdirectory: "Fixtures"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,
                                                                                       isDirectory: true)
        let modelCache = directory.appendingPathComponent("model", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try BoazStore.inMemory()
        let retrieval = PageMemoryRetrieval(store: store, embedder: NoLegacyEmbedding())
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let query = "How should I warm up at the start of a jog?"
        let target = try XCTUnwrap(URL(string: "https://fixture.invalid/01"))
        let decoy = try XCTUnwrap(URL(string: "https://fixture.invalid/02"))
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: target, title: "קצב ריצה",
                                     host: "fixture.invalid", text: "התחילו את הריצה בקצב רגוע, והגבירו רק לאחר עשר דקות חימום.",
                                     at: time)
        try await retrieval.remember(profileID: "p1", spaceID: nil, url: decoy, title: "קפה",
                                     host: "fixture.invalid", text: "כדי לנקות את מכונת האספרסו מריצים תכנית להסרת אבנית.",
                                     at: time)
        let fields = [target.absoluteString, decoy.absoluteString, "קצב ריצה", "קפה",
                      "התחילו את הריצה בקצב רגוע, והגבירו רק לאחר עשר דקות חימום.",
                      "כדי לנקות את מכונת האספרסו מריצים תכנית להסרת אבנית."]
        XCTAssertTrue(PageMemoryRetrieval.terms(from: query).allSatisfy { term in
            fields.allSatisfy { !$0.localizedCaseInsensitiveContains(term) }
        }, "The bilingual fixture cannot succeed through keyword matches")
        let before = try await retrieval.search(query, profileID: "p1",
                                                preferSpaceID: nil, now: time)
        XCTAssertTrue(before.isEmpty)
        XCTAssertFalse(PageMemoryModelDownload.isInstalled(in: modelCache))
        let clock = ContinuousClock()
        let start = clock.now
        try PageMemoryModelDownload.installArchive(at: archive, in: modelCache)
        let encoder = try await PageMemoryModelDownload.load(from: modelCache)
        XCTAssertTrue(PageMemoryModelDownload.isInstalled(in: modelCache))
        await retrieval.attachSemanticModel(encoder)
        let cursor = try await retrieval.backfillSemanticVectors()
        XCTAssertNotNil(cursor)
        let after = try await retrieval.search(query, profileID: "p1",
                                               preferSpaceID: nil, now: time)
        XCTAssertEqual(after.first?.page.url, target)
        // Start a new retrieval actor: the persisted archive is not needed for reload or ranking.
        let reopened = try await PageMemoryModelDownload.load(from: modelCache)
        let second = PageMemoryRetrieval(store: store, embedder: NoLegacyEmbedding(), semanticEmbedder: reopened)
        let reopenedHits = try await second.search(query, profileID: "p1",
                                                   preferSpaceID: nil, now: time)
        XCTAssertEqual(reopenedHits.first?.page.url, target)
        print("iPhone Simulator exact archive offline install, model reopen and cross-language retrieval: \(start.duration(to: clock.now))")
    }
}
