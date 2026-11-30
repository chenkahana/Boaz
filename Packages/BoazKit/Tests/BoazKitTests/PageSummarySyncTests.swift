import CloudKit
import Foundation
import GRDB
import Testing
@testable import BoazKit

@Suite("PageSummarySync")
struct PageSummarySyncTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let pageURL = URL(string: "https://example.com/article?id=7")!

    private func summary(profileID: String = "p1", url: URL? = nil, title: String = "An Article",
                         text: String = "Two plain sentences. About the article.", visitedAt: Date? = nil) -> PageSummary {
        PageSummary(profileID: profileID, deviceID: "phone", url: url ?? pageURL, title: title, summary: text,
                    visitedAt: visitedAt ?? t0, modifiedAt: visitedAt ?? t0)
    }

    private func store() throws -> BoazStore {
        let store = try BoazStore.inMemory()
        try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        try store.resetSyncState(reuploadAll: false)
        return store
    }

    /// A page-memory row as the Mac stores one, copied from `copiedFrom` when set.
    private func memory(_ id: String, url: URL? = nil, copiedFrom: PageSummary? = nil,
                        lastVisitedAt: Date? = nil) -> PageMemory {
        let url = url ?? pageURL
        let text = copiedFrom?.summary ?? "Text the Mac read itself."
        return PageMemory(id: id, profileID: "p1", spaceID: copiedFrom == nil ? "s1" : nil, url: url,
                          host: url.host() ?? "", title: "An Article", text: text,
                          contentHash: PageMemory.contentHash(text), language: nil, vector: nil,
                          capturedAt: t0, lastVisitedAt: lastVisitedAt ?? t0,
                          syncedSummaryID: copiedFrom?.id, sourceDeviceID: copiedFrom?.deviceID)
    }

    private func count(_ store: BoazStore) throws -> Int {
        try store.writer.read { db in try PageSummary.fetchCount(db) }
    }

    private func insertUnderSuppress(_ store: BoazStore, _ records: [any PersistableRecord]) throws {
        try store.writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO syncSuppress(id) VALUES (1)")
            for record in records { try record.insert(db) }
            try db.execute(sql: "DELETE FROM syncSuppress")
        }
    }

    // MARK: T1

    @Test func roundTrip() throws {
        let value = summary(url: URL(string: "https://example.com/a#section")!)
        #expect(value.url.absoluteString == "https://example.com/a")
        let record = SyncMapping.record(for: value)
        #expect(try SyncMapping.value(PageSummary.self, from: record) == value)
    }

    // MARK: T2

    @Test func addressTitleAndSummaryAreEncrypted() {
        let value = summary()
        let record = SyncMapping.record(for: value)
        #expect(Set(record.encryptedValues.allKeys()) == ["url", "title", "summary"])
        let plain = Set(record.allKeys()).subtracting(record.encryptedValues.allKeys())
        #expect(plain == ["profileID", "deviceID", "visitedAt", "modifiedAt"])
        #expect(record.recordID.recordName == "PageSummary:\(value.id)")
        #expect(!record.recordID.recordName.contains("example"))
        // One page read on two iPhones is one record.
        var other = value
        other.deviceID = "another-phone"
        #expect(SyncMapping.record(for: other).recordID == record.recordID)
    }

    // MARK: T3

    @Test func badRecordsAreRefused() async throws {
        let store = try store()
        let good = summary()

        let renamed = SyncMapping.record(for: good)
        let wrongName = CKRecord(recordType: "PageSummary", recordID: SyncMapping.recordID(.pageSummary, "not-the-hash"))
        for key in renamed.allKeys() { wrongName[key] = renamed[key] }
        for key in renamed.encryptedValues.allKeys() { wrongName.encryptedValues[key] = renamed.encryptedValues[key] }

        let incognito = SyncMapping.record(for: summary(profileID: PageMemoryPolicy.privateProfileID))
        let script = SyncMapping.record(for: summary(url: URL(string: "javascript:alert(1)")!))
        let oversize = SyncMapping.record(for: summary(url: URL(string: "https://example.com/long")!))
        oversize.encryptedValues["summary"] = String(repeating: "a", count: PageSummaryPolicy.maxSummary + 1)
        let missing = SyncMapping.record(for: summary(url: URL(string: "https://example.com/missing")!))
        missing["visitedAt"] = nil

        for record in [wrongName, incognito, oversize, missing] {
            #expect(throws: (any Error).self) { _ = try PageSummary(cloudRecord: record) }
        }
        try await store.applyServerChanges(modified: [wrongName, incognito, script, oversize, missing])
        #expect(try count(store) == 0)
    }

    // MARK: T4

    @Test func localWritesQueueServerWritesDont() async throws {
        let store = try store()
        let value = summary()
        try store.save([value])
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, value.id)])
        _ = try await store.writer.write { db in try PageSummary.deleteOne(db, key: value.id) }
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, value.id, isDeletion: true)])

        try store.resetSyncState(reuploadAll: false)
        try await store.applyServerChanges(modified: [SyncMapping.record(for: value)])
        #expect(try count(store) == 1)
        try await store.applyServerChanges(modified: [], deleted: [SyncMapping.recordID(.pageSummary, value.id)])
        #expect(try count(store) == 0)
        #expect(try store.pendingSyncChanges().isEmpty)
    }

    // MARK: T5

    @Test func serverDeletionRemovesTheCopyNotTheMacsOwnRow() async throws {
        let store = try store()
        let copied = summary()
        let macRead = summary(url: URL(string: "https://example.com/mac-read")!)
        try insertUnderSuppress(store, [copied, macRead, memory("copy", copiedFrom: copied),
                                        memory("own", url: macRead.url)])
        try await store.applyServerChanges(modified: [], deleted: [
            SyncMapping.recordID(.pageSummary, copied.id), SyncMapping.recordID(.pageSummary, macRead.id),
        ])
        #expect(try await store.pageMemory(ids: ["copy", "own"]).map(\.id) == ["own"])
        #expect(try store.pendingSyncChanges().isEmpty)
    }

    // MARK: T6

    @Test func folderNeverCarriesSummaries() throws {
        let store = try store()
        let value = summary()
        try store.save([value, Space(id: "s1", title: "Home", profileID: "p1", position: 0, modifiedAt: t0)])
        var written: [FolderLogFile] = []
        try store.flushToFolderLog(device: "mac") { written.append($0) }
        #expect(written.flatMap(\.entries).map(\.type) == ["Space"])
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, value.id)])

        let other = summary(url: URL(string: "https://example.com/other")!)
        let state = RecordState.stamped(try RecordState.fields(of: other), over: nil, groups: PageSummary.mergeGroups,
                                        known: RecordState.keys(of: other))
        try store.applyFolderEntries([FolderEntry(type: "PageSummary", id: other.id, state: state)], from: "phone", cursor: 1)
        #expect(try store.writer.read { db in try PageSummary.fetchOne(db, key: other.id) } == nil)
    }

    // MARK: T7 is in StoreMigrationTests.

    // MARK: T8

    @Test func accountSwitchDropsSummariesAndCopiesKeepsOwnPagesAndHistory() async throws {
        let store = try store()
        let copied = summary()
        try insertUnderSuppress(store, [copied, memory("copy", copiedFrom: copied),
                                        memory("own", url: URL(string: "https://example.com/mac-read")!)])
        store.recordVisit(profileID: "p1", url: pageURL, title: "An Article", at: t0)
        await store.waitForQueuedWrites()
        try store.deleteSyncedLibrary()
        #expect(try count(store) == 0)
        #expect(try await store.pageMemory(ids: ["copy", "own"]).map(\.id) == ["own"])
        #expect(try await store.history().count == 1)
        #expect(try store.pendingSyncChanges().isEmpty)
    }
    // MARK: T9

    @Test func recordingRefusesIncognitoAndSkipsARecentSameSummary() async throws {
        let store = try store()
        await #expect(throws: PageMemoryError.privateProfile) {
            try await store.recordPageSummary(profileID: PageMemoryPolicy.privateProfileID, deviceID: "phone",
                                              url: pageURL, title: "T", summary: "S", at: t0)
        }
        try await store.recordPageSummary(profileID: "p1", deviceID: "phone", url: pageURL, title: "T",
                                          summary: "S", at: t0)
        try store.resetSyncState(reuploadAll: false)
        try await store.recordPageSummary(profileID: "p1", deviceID: "phone", url: pageURL, title: "T",
                                          summary: "S", at: t0.addingTimeInterval(3600))
        #expect(try store.pendingSyncChanges().isEmpty)
        #expect(try await store.pageSummaryWrittenAt(profileID: "p1", url: pageURL) == t0)
        // A day later the same summary is written again (its visit moves on).
        try await store.recordPageSummary(profileID: "p1", deviceID: "phone", url: pageURL, title: "T",
                                          summary: "S", at: t0.addingTimeInterval(25 * 3600))
        #expect(try store.pendingSyncChanges().count == 1)
        #expect(try await store.pageSummaryCount(deviceID: "phone") == 1)
    }

    // MARK: T10

    @Test func purgeDeletesExpiredDeadProfileAndOverCapSummariesEverywhere() async throws {
        let store = try store()
        let old = summary(url: URL(string: "https://example.com/old")!, visitedAt: t0.addingTimeInterval(-91 * 86_400))
        let orphan = summary(profileID: "gone", url: URL(string: "https://example.com/orphan")!)
        var rows: [PageSummary] = [old, orphan]
        for i in 0...PageSummaryPolicy.maxPerProfile {
            rows.append(summary(url: URL(string: "https://example.com/\(i)")!, visitedAt: t0.addingTimeInterval(Double(i))))
        }
        try insertUnderSuppress(store, rows)
        let deleted = try await store.purgePageSummaries(before: t0.addingTimeInterval(-90 * 86_400))
        #expect(deleted == 3)
        #expect(try await store.pageSummaryCount(deviceID: nil) == PageSummaryPolicy.maxPerProfile)
        let oldestKept = rows[2]
        let pending = Set(try store.pendingSyncChanges())
        #expect(pending == [SyncPendingChange(.pageSummary, old.id, isDeletion: true),
                            SyncPendingChange(.pageSummary, orphan.id, isDeletion: true),
                            SyncPendingChange(.pageSummary, oldestKept.id, isDeletion: true)])
    }

    // MARK: T11

    @Test func ingestCopiesASummaryFoundFromAnySpace() async throws {
        let store = try store()
        let value = summary(title: "Hotel Principe Milan", text: "Check-in at the Milan hotel is at 3 PM.")
        try insertUnderSuppress(store, [value])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 1)
        let row = try #require(try await store.pageMemoryRow(profileID: "p1", url: pageURL))
        #expect(row.spaceID == nil && row.sourceDeviceID == "phone" && row.syncedSummaryID == value.id)
        #expect(row.vector != nil && row.summary == value.summary && row.lastVisitedAt == value.visitedAt)
        for space in ["home", "work", nil] {
            let hits = try await retrieval.search("milan hotel check-in", profileID: "p1", preferSpaceID: space, now: t0)
            #expect(hits.first?.page.syncedSummaryID == value.id)
        }
        #expect(try store.pendingSyncChanges().isEmpty)
        // Forget Pages From… › Pages Read on iPhone (V2): gone here and queued to leave iCloud.
        try await retrieval.forgetSyncedSummaries()
        #expect(try await retrieval.search("milan hotel check-in", profileID: "p1", preferSpaceID: nil, now: t0).isEmpty)
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, value.id, isDeletion: true)])
    }

    // MARK: T12

    @Test func ingestIsIdempotentAndReembedsAChangedSummaryOnce() async throws {
        let store = try store()
        let counter = EmbedCounter()
        let retrieval = PageMemoryRetrieval(store: store, embedder: counter)
        try insertUnderSuppress(store, [summary()])
        try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil)
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 0)
        #expect(counter.count == 1)

        let changed = summary(text: "A different summary now.", visitedAt: t0.addingTimeInterval(86_400))
        try await store.applyServerChanges(modified: [SyncMapping.record(for: changed)])
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 1)
        try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil)
        #expect(counter.count == 2)
        #expect(try await store.pageMemoryCount() == 1)
        #expect(try await store.pageMemoryRow(profileID: "p1", url: pageURL)?.text == changed.summary)
    }

    // MARK: T13

    @Test func aPageTheMacReadItselfOnlyMovesItsLastVisit() async throws {
        let store = try store()
        let own = memory("own")
        let later = summary(visitedAt: t0.addingTimeInterval(3600))
        try insertUnderSuppress(store, [own, later])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil)
        var expected = own
        expected.lastVisitedAt = later.visitedAt
        #expect(try await store.pageMemory(ids: ["own"]) == [expected])
        // Deleting the summary leaves the Mac's own row.
        try await store.forgetPageSummaries(deviceID: nil)
        #expect(try await store.pageMemoryCount() == 1)
    }

    // MARK: T14

    @Test func summariesTheMacWontKeepAreDeletedNotCopied() async throws {
        let store = try store()
        let excluded = summary(url: URL(string: "https://www.bank.com/statement")!)
        let expired = summary(url: URL(string: "https://example.com/expired")!, visitedAt: t0.addingTimeInterval(-40 * 86_400))
        let forgotten = summary(url: URL(string: "https://example.com/forgotten")!, visitedAt: t0.addingTimeInterval(-60))
        let kept = summary(url: URL(string: "https://example.com/kept")!, visitedAt: t0)
        try insertUnderSuppress(store, [excluded, expired, forgotten, kept])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.ingestSyncedSummaries(cutoff: t0.addingTimeInterval(-30 * 86_400), excludedHosts: ["bank.com"],
                                                  forgottenBefore: t0.addingTimeInterval(-1))
        #expect(try await store.pageMemoryCount() == 1)
        #expect(try await store.pageSummaryCount(deviceID: nil) == 1)
        #expect(Set(try store.pendingSyncChanges()) == Set([excluded, expired, forgotten].map {
            SyncPendingChange(.pageSummary, $0.id, isDeletion: true)
        }))
    }

    // MARK: T15

    @Test func forgetAllForgetsSummariesEverywhere() async throws {
        let store = try store()
        let copied = summary()
        let waiting = summary(url: URL(string: "https://example.com/waiting")!)
        try insertUnderSuppress(store, [copied, waiting, memory("copy", copiedFrom: copied),
                                        memory("own", url: URL(string: "https://example.com/mac-read")!)])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.forgetAll()
        #expect(try await store.pageMemoryCount() == 0)
        #expect(try await store.pageSummaryCount(deviceID: nil) == 0)
        #expect(Set(try store.pendingSyncChanges()) == [SyncPendingChange(.pageSummary, copied.id, isDeletion: true),
                                                         SyncPendingChange(.pageSummary, waiting.id, isDeletion: true)])
    }

    // MARK: T16

    @Test func theCapDroppingACopyDeletesItsSummary() async throws {
        let store = try store()
        let copied = summary(visitedAt: t0.addingTimeInterval(-10))
        try insertUnderSuppress(store, [copied, memory("copy", copiedFrom: copied, lastVisitedAt: copied.visitedAt)])
        try await store.writer.write { db in
            for i in 0..<PageMemoryPolicy.maxPagesPerProfile {
                try db.execute(sql: """
                    INSERT INTO pageMemory (id, profileID, url, host, title, text, contentHash, capturedAt, lastVisitedAt)
                    VALUES (?, 'p1', ?, 'example.com', 'T', 'x', 'h', ?, ?)
                    """, arguments: ["m\(i)", "https://example.com/m\(i)", t0, t0])
            }
        }
        try store.resetSyncState(reuploadAll: false)
        let deleted = try await store.purgePageMemory(before: .distantPast)
        #expect(deleted == 1)
        #expect(try await store.pageMemory(ids: ["copy"]).isEmpty)
        #expect(try await store.pageSummaryCount(deviceID: nil) == 0)
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, copied.id, isDeletion: true)])
    }

    // MARK: Energy

    @Test func modelSummariesAreRateLimited() {
        var limit = SummaryRateLimit(limit: 2, window: 600)
        let taken = [0, 1, 2, 601].map { limit.take(at: t0.addingTimeInterval($0)) }
        #expect(taken == [true, true, false, true])
    }
}

/// Counts embeddings, for checking that unchanged summaries aren't embedded again.
private final class EmbedCounter: SentenceEmbedder, @unchecked Sendable {
    private let lock = NSLock()
    private var embedded = 0
    var count: Int { lock.withLock { embedded } }

    func embed(_ text: String) -> (language: String, vector: [Float])? {
        lock.withLock { embedded += 1 }
        return FakeEmbedder().embed(text)
    }
}
