import Foundation
import GRDB
import Testing
@testable import BoazKit

@Suite("Store migrations")
struct StoreMigrationTests {
    private func temporaryDatabaseURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BoazKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("boaz.sqlite")
    }

    @Test func freshStoreRunsEveryMigration() throws {
        let store = try BoazStore.inMemory()
        let tables = try store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        for expected in ["profile", "space", "sidebarItem", "archiveItem", "historyVisit",
                         "syncState", "syncPending", "syncRecordMeta", "syncFieldState", "syncPeer",
                         "device", "tabEngineChoice", "siteEngineRule", "siteEngineRuleRecord",
                         "protectedEngineSeed", "liveFolderState", "spaceRoute", "tabSpaceOverride", "pageMemory", "pageSummary", "pageMemoryState", "localDevice"] {
            #expect(tables.contains(expected), "missing table \(expected)")
        }
        // And a migrated store is immediately usable.
        #expect(try store.isEmpty())
    }

    @Test func storeFromBeforeSyncMigratesAndQueuesExistingRows() throws {
        let url = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // The v1 schema, as the first shipped migration created it.
        do {
            let queue = try DatabaseQueue(path: url.path)
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE profile (id TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL,
                        dataStoreID BLOB NOT NULL, isDefault INTEGER NOT NULL,
                        modifiedAt TEXT NOT NULL, deletedAt TEXT);
                    CREATE TABLE space (id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL,
                        icon TEXT, themeJSON BLOB, profileID TEXT NOT NULL, position REAL NOT NULL,
                        modifiedAt TEXT NOT NULL, deletedAt TEXT);
                    CREATE TABLE sidebarItem (id TEXT NOT NULL PRIMARY KEY, spaceID TEXT,
                        profileID TEXT NOT NULL, parentID TEXT, kind TEXT NOT NULL, containerKind TEXT,
                        title TEXT, url TEXT, isUnread INTEGER NOT NULL, isExpanded INTEGER NOT NULL,
                        position REAL NOT NULL, createdAt TEXT NOT NULL, lastActiveAt TEXT,
                        modifiedAt TEXT NOT NULL, deletedAt TEXT);
                    CREATE TABLE archiveItem (id TEXT NOT NULL PRIMARY KEY, profileID TEXT NOT NULL,
                        spaceID TEXT, title TEXT, url TEXT NOT NULL, archivedAt TEXT NOT NULL,
                        reason TEXT NOT NULL, modifiedAt TEXT NOT NULL, deletedAt TEXT);
                    CREATE INDEX idx_space_profileID ON space(profileID);
                    CREATE INDEX idx_sidebarItem_spaceID ON sidebarItem(spaceID);
                    CREATE INDEX idx_sidebarItem_parentID ON sidebarItem(parentID);
                    CREATE INDEX idx_archiveItem_archivedAt ON archiveItem(archivedAt);
                    """)
                try db.execute(sql: """
                    INSERT INTO space (id, title, icon, themeJSON, profileID, position, modifiedAt, deletedAt)
                    VALUES ('s1', 'Old Space', NULL, NULL, 'p1', 0, '2026-01-01 00:00:00.000', NULL);
                    INSERT INTO sidebarItem (id, spaceID, profileID, parentID, kind, containerKind,
                        title, url, isUnread, isExpanded, position, createdAt, lastActiveAt, modifiedAt, deletedAt)
                    VALUES ('tab1', 's1', 'p1', NULL, 'tab', NULL, 'Example', 'https://example.com',
                        0, 1, 0, '2026-01-01 00:00:00.000', NULL, '2026-01-01 00:00:00.000', NULL);
                    """)
                // The v1 migration ran to make this database; later migrations must run, not v1 again.
                try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v1')")
            }
            try queue.close()
        }

        // Opening through BoazStore migrates v2…v9 over the old database.
        let store = try BoazStore(writer: DatabaseQueue(path: url.path))
        let sidebar = try store.sidebar()
        #expect(sidebar.spaces.map(\.id) == ["s1"])
        #expect(sidebar.items.map(\.id) == ["tab1"])
        #expect(sidebar.items.first?.title == "Example")

        // The sync migration backfills the pending queue with what was already there.
        let pending = Set(try store.pendingSyncChanges().map { "\($0.recordType):\($0.recordID)" })
        #expect(pending.contains("Space:s1"))
        #expect(pending.contains("SidebarItem:tab1"))

        // New writes land in the migrated schema (v5 and v9 added these columns).
        var tab = try #require(sidebar.items.first)
        tab.deviceID = "d1"
        try store.save([tab])
        #expect(try store.sidebar().items.first?.deviceID == "d1")
    }
    // PLAN-21 T7: v13 only adds. A v12 library keeps every row; the new columns are nil and nothing is queued.
    @Test func v12LibraryKeepsEveryRowThroughPageSummarySync() throws {
        let url = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        do {
            let queue = try DatabaseQueue(path: url.path)
            try BoazStore.migrator.migrate(queue, upTo: "v12-page-memory-summary")
            let store = try BoazStore(writer: queue, migrate: false)
            try store.save([
                Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0),
                Space(id: "s1", title: "Home", profileID: "p1", position: 0, modifiedAt: t0),
            ])
            store.recordVisit(profileID: "p1", url: URL(string: "https://example.com/read")!, title: "Read", at: t0)
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO pageMemory (id, profileID, spaceID, url, host, title, text, contentHash, language,
                        vector, summary, capturedAt, lastVisitedAt)
                    VALUES ('m1', 'p1', 's1', 'https://example.com/read', 'example.com', 'Read', 'Text', 'hash',
                        NULL, NULL, 'A summary.', '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000')
                    """)
            }
            try store.resetSyncState(reuploadAll: false)
            try queue.close()
        }

        let store = try BoazStore(writer: DatabaseQueue(path: url.path))
        #expect(try store.sidebar().profiles.map(\.id) == ["p1"])
        #expect(try store.sidebar().spaces.map(\.id) == ["s1"])
        let history = try store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM historyVisit") }
        #expect(history == 1)
        let page = try store.writer.read { db in try PageMemory.fetchOne(db, key: "m1") }
        #expect(page?.summary == "A summary." && page?.text == "Text")
        #expect(page?.syncedSummaryID == nil && page?.sourceDeviceID == nil)
        #expect(try store.pendingSyncChanges().isEmpty)
        #expect(try store.writer.read { db in try PageSummary.fetchCount(db) } == 0)
    }

    // PLAN-23: v15 rebuilds `pageSummary` without UNIQUE(profileID, url). Every row stays, nothing is queued, and the
    // index and triggers come back.
    @Test func v14LibraryKeepsEverySummaryThroughTheRebuild() throws {
        let url = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let page = URL(string: "https://example.com/read")!
        let old = PageSummary(id: String(repeating: "a", count: 64), profileID: "p1", deviceID: "phone", url: page,
                              title: "Read", summary: "A summary.", visitedAt: t0, modifiedAt: t0)
        do {
            let queue = try DatabaseQueue(path: url.path)
            try BoazStore.migrator.migrate(queue, upTo: "v14-page-memory-states")
            let store = try BoazStore(writer: queue, migrate: false)
            try store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0), old])
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO pageMemory (id, profileID, url, host, title, text, contentHash, capturedAt,
                        lastVisitedAt, syncedSummaryID, sourceDeviceID)
                    VALUES ('copy', 'p1', ?, 'example.com', 'Read', 'A summary.', 'h', ?, ?, ?, 'phone')
                    """, arguments: [page.absoluteString, t0, t0, old.id])
            }
            try store.resetSyncState(reuploadAll: false)
            try queue.close()
        }

        let store = try BoazStore(writer: DatabaseQueue(path: url.path))
        #expect(try store.writer.read { db in try PageSummary.fetchAll(db) } == [old])
        #expect(try store.pendingSyncChanges().isEmpty)
        let indexes = try store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'pageSummary'")
        }
        #expect(indexes.contains("pageSummary_on_visitedAt"))
        // Another entry of the same page now fits, and local writes queue again.
        let newer = PageSummary(profileID: "p1", deviceID: "mac", url: page, title: "Read", summary: "Newer.",
                                visitedAt: t0, modifiedAt: t0, capturedAt: t0, contentHash: "c")
        try store.save([newer])
        #expect(try store.pendingSyncChanges() == [SyncPendingChange(.pageSummary, newer.id)])
        // Deleting a summary still deletes its copy.
        _ = try store.writer.write { db in try PageSummary.deleteOne(db, key: old.id) }
        #expect(try store.writer.read { db in try PageMemory.fetchCount(db) } == 0)
    }
}
