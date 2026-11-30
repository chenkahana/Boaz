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
}
