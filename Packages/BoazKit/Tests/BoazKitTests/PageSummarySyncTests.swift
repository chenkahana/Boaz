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
                         text: String = "Two plain sentences. About the article.", visitedAt: Date? = nil,
                         deviceID: String = "phone") -> PageSummary {
        PageSummary(profileID: profileID, deviceID: deviceID, url: url ?? pageURL, title: title, summary: text,
                    visitedAt: visitedAt ?? t0, modifiedAt: visitedAt ?? t0, capturedAt: visitedAt ?? t0,
                    contentHash: PageMemoryStateFingerprint(text: text).textHash)
    }

    /// A page state as a device keeps one, captured at `at`.
    private func pageState(_ text: String = "Flights to Paris from £445.", url: URL? = nil, profileID: String = "p1",
                           spaceID: String? = "s1", at date: Date? = nil) -> PageMemoryState {
        PageMemoryState(profileID: profileID, spaceID: spaceID, url: url ?? pageURL, host: "example.com",
                        title: "An Article", summary: "Summary of: \(text)",
                        fingerprint: PageMemoryStateFingerprint(text: text), language: nil, vector: nil,
                        capturedAt: date ?? t0)
    }

    private func entries(_ store: BoazStore) throws -> [PageSummary] {
        try store.writer.read { db in try PageSummary.order(Column("visitedAt")).fetchAll(db) }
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

    @Test func everythingButTheIdsIsEncrypted() {
        let value = summary()
        let record = SyncMapping.record(for: value)
        #expect(Set(record.encryptedValues.allKeys()) == ["url", "title", "summary", "visitedAt", "modifiedAt"])
        let plain = Set(record.allKeys()).subtracting(record.encryptedValues.allKeys())
        #expect(plain == ["profileID", "deviceID"])
        #expect(record.recordID.recordName == "PageSummary:\(value.id)")
        #expect(!record.recordID.recordName.contains("example"))
        // One page read on two iPhones is two records: every entry has one writer.
        let other = summary(deviceID: "another-phone")
        #expect(SyncMapping.record(for: other).recordID != record.recordID)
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
        missing.encryptedValues["visitedAt"] = nil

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

    @Test func syncingRefusesIncognitoAndSkipsARecentSameEntry() async throws {
        let store = try store()
        await #expect(throws: PageMemoryError.privateProfile) {
            try await store.syncPageSummary(of: pageState(profileID: PageMemoryPolicy.privateProfileID),
                                            deviceID: "phone", now: t0)
        }
        var state = pageState()
        try await store.appendPageState(state)
        try await store.syncPageSummary(of: state, deviceID: "phone", now: t0)
        try store.resetSyncState(reuploadAll: false)
        state.lastSeenAt = t0.addingTimeInterval(3600)
        #expect(try await !store.syncPageSummary(of: state, deviceID: "phone", now: state.lastSeenAt))
        #expect(try store.pendingSyncChanges().isEmpty)
        // A day later the same content's entry is written again (its visit moves on).
        state.lastSeenAt = t0.addingTimeInterval(25 * 3600)
        #expect(try await store.syncPageSummary(of: state, deviceID: "phone", now: state.lastSeenAt))
        #expect(try store.pendingSyncChanges().count == 1)
        #expect(try entries(store).map(\.visitedAt) == [state.lastSeenAt])
    }

    // MARK: T10

    @Test func purgeDeletesExpiredDeadProfileAndOverCapSummariesEverywhere() async throws {
        let store = try store()
        store.setLocalDeviceID("phone")
        let old = summary(url: URL(string: "https://example.com/old")!, visitedAt: t0.addingTimeInterval(-91 * 86_400))
        let orphan = summary(profileID: "gone", url: URL(string: "https://example.com/orphan")!)
        let notYetHere = summary(profileID: "later", url: URL(string: "https://example.com/later")!)
        try store.save([Profile(id: "gone", name: "Gone", isDefault: false, modifiedAt: t0, deletedAt: t0)])
        try store.resetSyncState(reuploadAll: false)
        var rows: [PageSummary] = [old, orphan, notYetHere]
        for i in 0...PageSummaryPolicy.maxPerProfile {
            rows.append(summary(url: URL(string: "https://example.com/\(i)")!, visitedAt: t0.addingTimeInterval(Double(i))))
        }
        try insertUnderSuppress(store, rows)
        let deleted = try await store.purgePageSummaries(now: t0)
        #expect(deleted == 3)
        // The cap's survivors, plus the summary whose profile hasn't arrived yet.
        #expect(try await store.pageSummaryCount(deviceID: nil) == PageSummaryPolicy.maxPerProfile + 1)
        let oldestKept = rows[3]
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

    @Test func summariesTheMacWontKeepAreDeletedNotCopiedAndExpiredOnesWait() async throws {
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
        // Past this Mac's 30 days but not the 90 every device keeps: skipped, not deleted.
        #expect(try entries(store).map(\.id) == [expired.id, kept.id])
        #expect(Set(try store.pendingSyncChanges()) == Set([excluded, forgotten].map {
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

    @Test func theCapNeverDropsACopyOrItsEntry() async throws {
        let store = try store()
        let copied = summary(visitedAt: t0.addingTimeInterval(-10))
        try insertUnderSuppress(store, [copied, memory("copy", copiedFrom: copied, lastVisitedAt: copied.visitedAt)])
        try await store.writer.write { db in
            for i in 0...PageMemoryPolicy.maxPagesPerProfile {
                try db.execute(sql: """
                    INSERT INTO pageMemory (id, profileID, url, host, title, text, contentHash, capturedAt, lastVisitedAt)
                    VALUES (?, 'p1', ?, 'example.com', 'T', 'x', 'h', ?, ?)
                    """, arguments: ["m\(i)", "https://example.com/m\(i)", t0, t0])
            }
        }
        try store.resetSyncState(reuploadAll: false)
        let deleted = try await store.purgePageMemory(before: .distantPast)
        // The oldest of this device's own rows goes; the older copy and its entry stay, so nothing is re-copied.
        #expect(deleted == 1)
        #expect(try await store.pageMemory(ids: ["copy"]).count == 1)
        #expect(try await store.pageSummaryCount(deviceID: nil) == 1)
        #expect(try store.pendingSyncChanges().isEmpty)
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "mac")
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 0)
    }

    // MARK: Review fixes

    @Test func aSummaryArrivingBeforeItsProfileWaitsAndIsCopiedLater() async throws {
        let store = try store()
        let early = summary(profileID: "p2")
        try await store.applyServerChanges(modified: [SyncMapping.record(for: early)])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 0)
        _ = try await store.purgePageSummaries(now: t0)
        #expect(try await store.pageSummaryCount(deviceID: nil) == 1)
        #expect(try store.pendingSyncChanges().isEmpty)

        let profile = Profile(id: "p2", name: "Work", isDefault: false, modifiedAt: t0)
        try await store.applyServerChanges(modified: [SyncMapping.record(for: profile)])
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 1)
        #expect(try await store.pageMemoryRow(profileID: "p2", url: pageURL)?.syncedSummaryID == early.id)
    }

    @Test func forgettingLeavesNoSummaryTextInSyncBookkeeping() async throws {
        let store = try store()
        let values = [summary(), summary(url: URL(string: "https://example.com/b")!)]
        try store.save(values)
        _ = try await store.didSave(serverRecords: values.map { SyncMapping.record(for: $0) })
        let baseHasText = { try store.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncRecordMeta WHERE base IS NOT NULL AND recordType = 'PageSummary'")
        } }
        #expect(try baseHasText() == 2)
        try await store.forgetPageSummaries(deviceID: "phone")
        #expect(try baseHasText() == 0)
        // The deletes still go up: they need only the record IDs.
        #expect(Set(try store.pendingSyncChanges()) == Set(values.map { SyncPendingChange(.pageSummary, $0.id, isDeletion: true) }))
    }

    @Test func theMacReadingACopiedPageMakesItItsOwn() async throws {
        let store = try store()
        let copied = summary()
        let alsoCopied = summary(url: URL(string: "https://example.com/same-text")!)
        try insertUnderSuppress(store, [copied, alsoCopied, memory("copy", copiedFrom: copied),
                                        memory("copy2", url: alsoCopied.url, copiedFrom: alsoCopied)])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        // New text: stored over the copy. The same text as the summary: only refreshed. Both become Mac rows.
        try await retrieval.remember(profileID: "p1", spaceID: "s1", url: pageURL, title: "An Article",
                                     host: "example.com", text: "The page as the Mac read it.")
        try await retrieval.remember(profileID: "p1", spaceID: "s1", url: alsoCopied.url, title: "An Article",
                                     host: "example.com", text: alsoCopied.summary)
        try await store.forgetPageSummaries(deviceID: nil)
        let rows = try await store.pageMemory(ids: ["copy", "copy2"])
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.syncedSummaryID == nil && $0.sourceDeviceID == nil })
    }

    @Test func neverRememberForgetsCopiedPagesOnThatHost() async throws {
        let store = try store()
        let bank = summary(url: URL(string: "https://www.bank.com/statement")!)
        let other = summary()
        try insertUnderSuppress(store, [bank, other, memory("bank", url: bank.url, copiedFrom: bank)])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.forgetSyncedSummaries(onHost: "bank.com")
        #expect(try await store.pageSummaryCount(deviceID: nil) == 1)
        #expect(try await store.pageMemory(ids: ["bank"]).isEmpty)
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, bank.id, isDeletion: true)])
    }

    // MARK: PLAN-23: one database, both ways

    @Test func aMacEntryRoundTripsUnderItsFingerprint() async throws {
        let store = try store()
        let state = pageState()
        try await store.appendPageState(state)
        try await store.syncPageSummary(of: state, deviceID: "mac", now: t0)
        let entry = try #require(try entries(store).first)
        #expect(entry.deviceID == "mac" && entry.summary == state.summary && entry.visitedAt == state.lastSeenAt)
        #expect(entry.id == PageSummary.identifier(profileID: "p1", deviceID: "mac", url: pageURL,
                                                   captureDay: "2023-11-14", contentHash: state.contentHash))
        let record = SyncMapping.record(for: entry)
        #expect(Set(record.allKeys()) == ["url", "title", "summary", "visitedAt", "modifiedAt", "profileID", "deviceID"])
        #expect(try SyncMapping.value(PageSummary.self, from: record) == entry)
        // Same content, same day, same device: one id, whichever state. Another device, changed content, or
        // another day: a new one.
        let sameLater = pageState(at: t0.addingTimeInterval(3600))
        #expect(PageSummary(of: sameLater, deviceID: "mac", modifiedAt: t0).id == entry.id)
        #expect(PageSummary(of: sameLater, deviceID: "phone", modifiedAt: t0).id != entry.id)
        #expect(PageSummary(of: pageState("Flights to Paris from £399.", at: t0), deviceID: "mac",
                            modifiedAt: t0).id != entry.id)
        #expect(PageSummary(of: pageState(at: t0.addingTimeInterval(86_400)), deviceID: "mac",
                            modifiedAt: t0).id != entry.id)
    }

    @Test func aNewerStateReplacesThatDaysEntryAtMostOnceAnHour() async throws {
        let store = try store()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "mac")
        let first = PageMemoryStateFingerprint(text: "Flights to Paris from £445.")
        let second = PageMemoryStateFingerprint(text: "Flights to Paris from £399.")
        try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: pageURL, title: "Flights",
                                          host: "example.com", summary: "From £445.", fingerprint: first,
                                          capturedAt: t0)
        let firstID = try #require(try entries(store).first?.id)
        // 20 minutes later the price changed: a new state, but that day's entry stays for now.
        try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: pageURL, title: "Flights",
                                          host: "example.com", summary: "From £399.", fingerprint: second,
                                          capturedAt: t0.addingTimeInterval(20 * 60))
        #expect(try entries(store).map(\.id) == [firstID])
        // The held-back state is written at the page's next touch past the hour.
        try store.resetSyncState(reuploadAll: false)
        #expect(try await retrieval.touchState(profileID: "p1", url: pageURL, fingerprint: second,
                                               at: t0.addingTimeInterval(65 * 60)))
        let replaced = try entries(store)
        #expect(replaced.count == 1 && replaced[0].id != firstID && replaced[0].summary == "From £399.")
        #expect(Set(try store.pendingSyncChanges()) == [SyncPendingChange(.pageSummary, firstID, isDeletion: true),
                                                         SyncPendingChange(.pageSummary, replaced[0].id)])
        // The next day the same page changes again: a new entry beside the earlier day's.
        try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: pageURL, title: "Flights",
                                          host: "example.com", summary: "From £420.",
                                          fingerprint: PageMemoryStateFingerprint(text: "Flights to Paris from £420."),
                                          capturedAt: t0.addingTimeInterval(86_400))
        #expect(try entries(store).count == 2)
    }

    @Test func unchangedContentMovesItsEntryAtMostOnceADay() async throws {
        let store = try store()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "phone")
        let fingerprint = PageMemoryStateFingerprint(text: "Check-in at the Milan hotel is at 3 PM.")
        try await retrieval.rememberState(profileID: "p1", spaceID: nil, url: pageURL, title: "Hotel",
                                          host: "example.com", summary: "Check-in at 3 PM.",
                                          fingerprint: fingerprint, capturedAt: t0)
        try store.resetSyncState(reuploadAll: false)
        #expect(try await retrieval.touchState(profileID: "p1", url: pageURL, fingerprint: fingerprint,
                                               at: t0.addingTimeInterval(3 * 3600)))
        #expect(try store.pendingSyncChanges().isEmpty)
        let nextDay = t0.addingTimeInterval(25 * 3600)
        #expect(try await retrieval.touchState(profileID: "p1", url: pageURL, fingerprint: fingerprint, at: nextDay))
        #expect(try entries(store).map(\.visitedAt) == [nextDay])
        #expect(try store.pendingSyncChanges().count == 1)
    }

    @Test func otherDevicesEntriesNeverBounce() async throws {
        // This is the iPhone; the entry is the Mac's.
        let store = try store()
        store.setLocalDeviceID("phone")
        let macState = pageState(spaceID: nil)
        let macEntry = PageSummary(of: macState, deviceID: "mac", modifiedAt: t0)
        #expect(SyncMapping.record(for: macEntry).recordID.recordName == "PageSummary:\(macEntry.id)")
        try await store.applyServerChanges(modified: [SyncMapping.record(for: macEntry)])
        #expect(try store.pendingSyncChanges().isEmpty)
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "phone")
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 1)
        #expect(try await store.pageMemoryRow(profileID: "p1", url: pageURL)?.sourceDeviceID == "mac")
        // The iPhone reading the same content that day writes its own entry, never the Mac's, and its own are never
        // copied.
        try await retrieval.rememberState(profileID: "p1", spaceID: nil, url: pageURL, title: macState.title,
                                          host: "example.com", summary: macState.summary,
                                          fingerprint: PageMemoryStateFingerprint(of: macState),
                                          capturedAt: t0.addingTimeInterval(3600))
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: .distantPast, excludedHosts: [], forgottenBefore: nil) == 0)
        #expect(try entries(store).map(\.deviceID) == ["mac", "phone"])
        #expect(try store.pendingSyncChanges().map(\.recordID) == entries(store).filter { $0.deviceID == "phone" }.map(\.id))
    }

    @Test func entriesExpireAtNinetyDaysWhateverThePicker() async throws {
        let store = try store()
        let old = summary(url: URL(string: "https://example.com/old")!, visitedAt: t0.addingTimeInterval(-91 * 86_400))
        let month = summary(url: URL(string: "https://example.com/month")!, visitedAt: t0.addingTimeInterval(-40 * 86_400))
        try insertUnderSuppress(store, [old, month])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "mac")
        // A Mac keeping a year still deletes the 91-day-old entry everywhere.
        try await retrieval.purge(retentionDays: 365, now: t0)
        #expect(try entries(store).map(\.id) == [month.id])
        // A Mac keeping 30 days skips the 40-day-old one: not copied, not deleted, not picked again.
        let cutoff = t0.addingTimeInterval(-30 * 86_400)
        #expect(try await retrieval.ingestSyncedSummaries(cutoff: cutoff, excludedHosts: [], forgottenBefore: nil) == 0)
        #expect(try await store.pageSummariesToProject(excludingDeviceID: "mac", cutoff: cutoff, limit: 200).isEmpty)
        #expect(try entries(store).map(\.id) == [month.id])
        #expect(try await store.pageMemoryCount() == 0)
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, old.id, isDeletion: true)])
    }

    @Test func aServerDeletionOfAnOwnEntryForgetsThePageHere() async throws {
        let store = try store()
        store.setLocalDeviceID("mac")
        let now = Date.now
        let forgotten = pageState(at: now.addingTimeInterval(-3600))
        let expiring = pageState(url: URL(string: "https://example.com/expiring")!,
                                 at: now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400 + 3600))
        let kept = pageState(url: URL(string: "https://example.com/kept")!, at: now.addingTimeInterval(-3600))
        for state in [forgotten, expiring, kept] {
            try await store.appendPageState(state)
            try await store.syncPageSummary(of: state, deviceID: "mac", now: state.capturedAt)
        }
        try insertUnderSuppress(store, [memory("own", lastVisitedAt: now), memory("ownKept", url: kept.url)])
        try store.resetSyncState(reuploadAll: false)
        let deleted = [forgotten, expiring].map { PageSummary(of: $0, deviceID: "mac", modifiedAt: now).id }
        try await store.applyServerChanges(modified: [], deleted: deleted.map { SyncMapping.recordID(.pageSummary, $0) })
        #expect(try await store.pageStates(profileID: "p1", url: forgotten.url).isEmpty)
        #expect(try await store.pageMemory(ids: ["own", "ownKept"]).map(\.id) == ["ownKept"])
        // Deleted at expiry age (by another device's clock), not forgotten: its states stay.
        #expect(try await store.pageStates(profileID: "p1", url: expiring.url).count == 1)
        #expect(try await store.pageStates(profileID: "p1", url: kept.url).count == 1)
        #expect(try entries(store).count == 1)
        #expect(try store.pendingSyncChanges().isEmpty)
    }

    @Test func localForgetsAndAccountSwitchesForgetNoStates() async throws {
        let store = try store()
        store.setLocalDeviceID("mac")
        let state = pageState(at: .now)
        try await store.appendPageState(state)
        try await store.syncPageSummary(of: state, deviceID: "mac", now: .now)
        try await store.forgetPageSummaries(deviceID: "mac")
        try await store.syncPageSummary(of: state, deviceID: "mac", now: .now)
        _ = try await store.purgePageSummaries(now: .now.addingTimeInterval(100 * 86_400))
        #expect(try entries(store).isEmpty)
        try await store.syncPageSummary(of: state, deviceID: "mac", now: .now)
        try store.deleteSyncedLibrary()
        #expect(try await store.pageStateCount() == 1)
        #expect(try await store.localDeviceID() == "mac")
    }

    @Test func forgettingOtherDevicesPagesOrASpaceDeletesTheRightEntries() async throws {
        let store = try store()
        store.setLocalDeviceID("mac")
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "mac")
        let phone = summary(url: URL(string: "https://example.com/phone")!)
        try insertUnderSuppress(store, [phone])
        let home = pageState(spaceID: "home")
        let work = pageState(url: URL(string: "https://example.com/work")!, spaceID: "work")
        for state in [home, work] {
            try await store.appendPageState(state)
            try await store.syncPageSummary(of: state, deviceID: "mac", now: t0)
        }
        try store.resetSyncState(reuploadAll: false)
        try await retrieval.forget(spaceID: "home")
        let homeEntry = PageSummary(of: home, deviceID: "mac", modifiedAt: t0).id
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, homeEntry, isDeletion: true)])
        try store.resetSyncState(reuploadAll: false)
        try await retrieval.forgetSyncedSummaries()
        #expect(try entries(store).map(\.deviceID) == ["mac"])
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, phone.id, isDeletion: true)])
        // Forget on the iPhone: the device's own states and entries, never another device's.
        let other = summary(url: URL(string: "https://example.com/other")!, deviceID: "other")
        try insertUnderSuppress(store, [other])
        try await retrieval.forgetPagesReadHere()
        #expect(try entries(store).map(\.id) == [other.id])
        #expect(try await store.pageStateCount() == 0)
    }

    @Test func searchCrossesProfilesButNeverIncognito() async throws {
        let store = try store()
        try store.save([Profile(id: "p2", name: "Work", isDefault: false, modifiedAt: t0)])
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder())
        try await retrieval.remember(profileID: "p1", spaceID: "s1", url: pageURL, title: "Hotel Principe Milan",
                                     host: "example.com", text: "Check-in at the Milan hotel is at 3 PM.", at: t0)
        try await retrieval.rememberState(profileID: "p1", spaceID: "s1", url: pageURL, title: "Hotel Principe Milan",
                                          host: "example.com", summary: "Check-in at the Milan hotel is at 3 PM.",
                                          fingerprint: PageMemoryStateFingerprint(text: "milan"), capturedAt: t0)
        try await store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO pageMemory (id, profileID, url, host, title, text, contentHash, capturedAt, lastVisitedAt)
                VALUES ('secret', 'incognito', 'https://example.com/secret', 'example.com', 'Milan hotel secret',
                        'Milan hotel check-in', 'h', ?, ?)
                """, arguments: [t0, t0])
        }
        // Asked from Work (Personal's page), and from every profile at once.
        #expect(try await retrieval.search("milan hotel check-in", profileID: "p2", preferSpaceID: nil, now: t0).isEmpty)
        let hits = try await retrieval.search("milan hotel check-in", profileID: nil, preferSpaceID: nil, now: t0)
        #expect(hits.map(\.page.profileID) == ["p1"])
        #expect(try await retrieval.searchStates("milan hotel", profileID: nil, now: t0).map(\.state.profileID) == ["p1"])
        #expect(try await retrieval.passage(of: pageURL, profileID: nil, query: "check-in") != nil)
        store.recordVisit(profileID: "p1", url: pageURL, title: "Hotel Principe Milan", at: t0)
        await store.waitForQueuedWrites()
        try await store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO historyVisit (id, profileID, url, title, visitedAt)
                VALUES ('secret', 'incognito', 'https://example.com/secret', 'Milan hotel secret', ?)
                """, arguments: [t0])
        }
        #expect(try await store.historyCandidates(profileID: nil, terms: ["milan"]).map(\.profileID) == ["p1"])
        #expect(try await store.recentHistory(profileID: nil).count == 1)
        #expect(try await store.historyCandidates(profileID: "p2", terms: ["milan"]).isEmpty)
    }

    @Test func capsNeverDeleteAnotherDevicesEntries() async throws {
        // This is the iPhone, holding more of the Mac's entries than one device's cap, and a few of its own.
        let store = try store()
        store.setLocalDeviceID("phone")
        var rows: [PageSummary] = []
        for i in 0...PageSummaryPolicy.maxPerProfile {
            rows.append(summary(url: URL(string: "https://example.com/\(i)")!, visitedAt: t0.addingTimeInterval(Double(i)),
                                deviceID: "mac"))
        }
        rows.append(summary(url: URL(string: "https://example.com/own")!))
        try insertUnderSuppress(store, rows)
        #expect(try await store.purgePageSummaries(now: t0) == 0)
        #expect(try store.pendingSyncChanges().isEmpty)
        // So the Mac never receives a deletion of its entries but an expiry or a forget.
    }

    @Test func anEntryIsNeverWrittenForAStateForgottenMeanwhile() async throws {
        let store = try store()
        let retrieval = PageMemoryRetrieval(store: store, embedder: FakeEmbedder(), deviceID: "phone")
        let state = pageState()
        try await store.appendPageState(state)
        // The capture read the state, then a Forget committed before its entry's write.
        let read = try #require(try await store.latestPageState(profileID: "p1", url: pageURL))
        try await retrieval.forgetPagesReadHere()
        #expect(try await !store.syncPageSummary(of: read, deviceID: "phone", now: t0))
        #expect(try entries(store).isEmpty)
    }

    @Test func ownDeletionsReplayedOrRacingAnUnsentSaveForgetNothing() async throws {
        let store = try store()
        store.setLocalDeviceID("mac")
        let now = Date.now
        let replaced = pageState(at: now.addingTimeInterval(-3600))
        let remade = pageState(url: URL(string: "https://example.com/remade")!, at: now.addingTimeInterval(-3600))
        let bumped = pageState(url: URL(string: "https://example.com/bumped")!,
                               at: now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400 + 3600))
        for state in [replaced, remade, bumped] {
            try await store.appendPageState(state)
            try await store.syncPageSummary(of: state, deviceID: "mac", now: state.capturedAt)
        }
        let ids = [replaced, remade, bumped].map { PageSummary(of: $0, deviceID: "mac", modifiedAt: now).id }
        _ = try await store.didSave(serverRecords: try entries(store).map { SyncMapping.record(for: $0) })
        try await store.writer.write { db in
            // Replaced here (already gone), deleted then made again and unsent, and seen again with the bump unsent.
            _ = try PageSummary.deleteOne(db, key: ids[0])
            var again = try PageSummary.fetchOne(db, key: ids[1])!
            _ = try PageSummary.deleteOne(db, key: ids[1])
            again.modifiedAt = now
            try again.insert(db)
            try db.execute(sql: "UPDATE pageSummary SET visitedAt = ?, modifiedAt = ? WHERE id = ?",
                           arguments: [now, now, ids[2]])
        }
        try await store.applyServerChanges(modified: [], deleted: ids.map { SyncMapping.recordID(.pageSummary, $0) })
        #expect(try await store.pageStateCount() == 3)
    }

    @Test func historyForAskStopsAtACutoff() async throws {
        let store = try store()
        store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/milan-old")!, title: "Milan, long ago",
                          at: t0.addingTimeInterval(-100 * 86_400))
        store.recordVisit(profileID: "p1", url: pageURL, title: "Milan hotel", at: t0)
        await store.waitForQueuedWrites()
        let recent = try await store.historyCandidates(profileID: nil, terms: ["milan"],
                                                       since: t0.addingTimeInterval(-90 * 86_400))
        #expect(recent.map(\.url) == [pageURL])
        #expect(try await store.historyCandidates(profileID: nil, terms: ["milan"]).count == 2)
    }

    @Test func entryNamesMustBeSHA256Hex() throws {
        let hex = String(repeating: "0123456789abcdef", count: 4)
        #expect(PageSummary.isWellFormedID(hex))
        for bad in [hex.uppercased(), String(hex.dropLast()), hex + "0", "not-the-hash",
                    String(hex.dropLast()) + "g"] {
            #expect(!PageSummary.isWellFormedID(bad))
        }
        // A name this device can't recompute (another device's fingerprint) is accepted as it is.
        let sent = SyncMapping.record(for: summary())
        let received = CKRecord(recordType: "PageSummary", recordID: SyncMapping.recordID(.pageSummary, hex))
        for key in sent.allKeys() { received[key] = sent[key] }
        for key in sent.encryptedValues.allKeys() { received.encryptedValues[key] = sent.encryptedValues[key] }
        #expect(try PageSummary(cloudRecord: received).id == hex)
    }

    @Test func summariesAreClippedAtASentence() {
        let sentence = "A sentence of about forty characters. "
        let long = String(repeating: sentence, count: 20)
        let clipped = PageSummary.clipped(long)
        #expect(clipped.count <= PageSummaryPolicy.maxSummary && clipped.hasSuffix("."))
        #expect(PageSummary.clipped(String(repeating: "word ", count: 200)).count <= PageSummaryPolicy.maxSummary)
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
