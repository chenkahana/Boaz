import Foundation
import GRDB

/// Local source of truth. Both apps read and write here; `BoazSync` mirrors it to CloudKit.
public final class BoazStore: Sendable {
    public let writer: any DatabaseWriter

    /// `migrate: false` is for app extensions: only the app process migrates the shared database.
    public init(writer: any DatabaseWriter, migrate: Bool = true) throws {
        self.writer = writer
        if migrate { try Self.migrator.migrate(writer) }
    }

    /// On-disk store in Application Support/Boaz.
    /// iOS app, widgets and share extension share one database through this App Group.
    public static let appGroup = "group.com.chenkahana.boaz"

    /// Opens the database in the App Group container when the entitlement is present, else in Application Support.
    /// An explicit applicationSupportDirectory selects the base directory without copying the database.
    /// Configured per GRDB's "Sharing a Database": the app and its extensions wait for each other's writes instead
    /// of failing with `SQLITE_BUSY`, and the iOS app suspends the database in the background
    /// (`Database.suspendNotification`) so it is never killed for holding a lock. Extensions pass `migrate: false`.
    public static func onDisk(appGroup: String? = nil, migrate: Bool = true,
                              applicationSupportDirectory: URL? = nil) throws -> BoazStore {
        let base = try applicationSupportDirectory ?? appGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
            ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Boaz", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        configuration.observesSuspensionNotifications = true
        let pool = try DatabasePool(path: dir.appendingPathComponent("boaz.sqlite").path, configuration: configuration)
        return try BoazStore(writer: pool, migrate: migrate)
    }

    /// Stops on-disk stores from taking new locks (iOS app going to the background), and lets them again.
    public static func suspendDatabases() { NotificationCenter.default.post(name: Database.suspendNotification, object: nil) }
    public static func resumeDatabases() { NotificationCenter.default.post(name: Database.resumeNotification, object: nil) }

    public static func inMemory() throws -> BoazStore {
        try BoazStore(writer: DatabaseQueue())
    }

    // MARK: Reads

    /// Live snapshot of the whole sidebar; emits on every committed change that alters it. A reader that falls behind
    /// gets only the newest.
    public func sidebarUpdates() -> AsyncValueObservation<Sidebar> {
        ValueObservation.tracking(Sidebar.fetch).removeDuplicates()
            .values(in: writer, bufferingPolicy: .bufferingNewest(1))
    }

    public func sidebar() throws -> Sidebar {
        try writer.read(Sidebar.fetch)
    }

    /// `sidebar()` read on the database's own queue: a large library takes ~100 ms to fetch, too long to block the
    /// main thread for.
    public func loadSidebar() async throws -> Sidebar {
        try await writer.read { try Sidebar.fetch($0) }
    }

    // MARK: Writes

    public func save(_ records: [any PersistableRecord]) throws {
        try writer.write { db in
            for record in records { try record.save(db) }
        }
    }

    /// Saves `records` without waiting for the database, which may be held by another process for seconds. Writes
    /// queued this way run in the order they were queued, before any write started later, so a caller on the main
    /// thread keeps its order without blocking. `failure` runs on the main actor.
    public func saveInBackground<Record: PersistableRecord & Sendable>(
        _ records: [Record], failure: @escaping @MainActor @Sendable (any Error) -> Void
    ) {
        writeInBackground({ db in for record in records { try record.save(db) } }, failure: failure)
    }

    /// Queues `updates` on the database's writer (see `saveInBackground`).
    func writeInBackground(_ updates: @escaping @Sendable (Database) throws -> Void,
                           failure: (@MainActor @Sendable (any Error) -> Void)? = nil) {
        writer.asyncWrite(updates) { _, result in
            guard case .failure(let error) = result, let failure else { return }
            Task { @MainActor in failure(error) }
        }
    }

    /// Returns once every write queued before it has run, without taking a database lock. Suspending the database
    /// or quitting fails the queued writes it would otherwise cut off.
    public func waitForQueuedWrites() async {
        try? await writer.writeWithoutTransaction { _ in }
    }

    /// `waitForQueuedWrites()` for a caller that can't wait asynchronously (the Mac app quitting).
    public func waitForQueuedWritesNow() {
        writer.writeWithoutTransaction { _ in }
    }

    public func isEmpty() throws -> Bool {
        try writer.read { db in try Space.fetchCount(db) == 0 }
    }

    // MARK: Schema

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "profile") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("dataStoreID", .blob).notNull()
                t.column("isDefault", .boolean).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(table: "space") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("icon", .text)
                t.column("themeJSON", .blob)
                t.column("profileID", .text).notNull().indexed()
                t.column("position", .double).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(table: "sidebarItem") { t in
                t.primaryKey("id", .text)
                t.column("spaceID", .text).indexed()
                t.column("profileID", .text).notNull()
                t.column("parentID", .text).indexed()
                t.column("kind", .text).notNull()
                t.column("containerKind", .text)
                t.column("title", .text)
                t.column("url", .text)
                t.column("isUnread", .boolean).notNull()
                t.column("isExpanded", .boolean).notNull()
                t.column("position", .double).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("lastActiveAt", .datetime)
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(table: "archiveItem") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("spaceID", .text)
                t.column("title", .text)
                t.column("url", .text).notNull()
                t.column("archivedAt", .datetime).notNull().indexed()
                t.column("reason", .text).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
        }
        // History stays on this device: it is never synced.
        migrator.registerMigration("v2-history") { db in
            try db.create(table: "historyVisit") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("url", .text).notNull().indexed()
                t.column("title", .text)
                t.column("visitedAt", .datetime).notNull().indexed()
            }
        }
        // CloudKit sync bookkeeping. Triggers queue every local change to a synced table; writes applied from
        // the server run while `syncSuppress` holds a row (inside the same transaction), so they are not echoed back.
        migrator.registerMigration("v3-sync") { db in
            try db.create(table: "syncState") { t in
                t.primaryKey("key", .text)
                t.column("value", .blob).notNull()
            }
            try db.create(table: "syncPending") { t in
                t.column("recordType", .text).notNull()
                t.column("recordID", .text).notNull()
                t.column("isDeletion", .boolean).notNull()
                t.primaryKey(["recordType", "recordID"])
            }
            try db.create(table: "syncRecordMeta") { t in
                t.column("recordType", .text).notNull()
                t.column("recordID", .text).notNull()
                t.column("systemFields", .blob).notNull()
                t.column("base", .blob)
                t.primaryKey(["recordType", "recordID"])
            }
            try db.create(table: "syncSuppress") { t in
                t.primaryKey("id", .integer)
            }
            // The tables that existed at v3; later synced tables add their triggers in their own migration.
            for type in [SyncRecordType.profile, .space, .sidebarItem, .archiveItem] {
                try createSyncTriggers(for: type, in: db)
            }
        }
        // Folder transport: per-field stamped state of every synced record, and how far each peer's log was read.
        migrator.registerMigration("v4-folder-sync") { db in
            try db.create(table: "syncFieldState") { t in
                t.column("recordType", .text).notNull()
                t.column("recordID", .text).notNull()
                t.column("state", .blob).notNull()
                t.primaryKey(["recordType", "recordID"])
            }
            try db.create(table: "syncPeer") { t in
                t.primaryKey("deviceID", .text)
                t.column("cursor", .integer).notNull()
            }
        }
        // Today tabs belong to the device they were opened on; devices sync so the others can name them.
        migrator.registerMigration("v5-devices") { db in
            try db.alter(table: "sidebarItem") { t in t.add(column: "deviceID", .text) }
            try db.create(table: "device") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("platform", .text).notNull()
                t.column("lastSeenAt", .datetime).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try createSyncTriggers(for: .device, in: db)
        }
        migrator.registerMigration("v6-local-engine-routing") { db in
            try db.create(table: "tabEngineChoice") { t in
                t.column("profileID", .text).notNull()
                t.column("tabID", .text).notNull()
                t.column("engine", .text).notNull()
                t.primaryKey(["profileID", "tabID"])
            }
            try db.create(table: "siteEngineRule") { t in
                t.column("profileID", .text).notNull()
                t.column("host", .text).notNull()
                t.column("pathPrefix", .text).notNull()
                t.column("engine", .text).notNull()
                t.column("reason", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["profileID", "host", "pathPrefix", "reason"])
            }
        }
        migrator.registerMigration("v7-protected-engine-seeds") { db in
            try db.create(table: "protectedEngineSeed") { t in
                t.primaryKey("profileID", .text)
                t.column("completedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v8-synced-site-engine-rules") { db in
            try db.create(table: "siteEngineRuleRecord") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("host", .text).notNull()
                t.column("pathPrefix", .text).notNull()
                t.column("reason", .text).notNull()
                t.column("engine", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.uniqueKey(["profileID", "host", "pathPrefix", "reason"])
            }
            for row in try Row.fetchAll(db, sql: "SELECT * FROM siteEngineRule") {
                guard let engine = StoredBrowserEngine(rawValue: row["engine"]),
                      let reason = SiteEngineRule.Reason(rawValue: row["reason"]) else {
                    throw SiteEngineRule.ValidationError.invalidHost
                }
                let path: String = row["pathPrefix"]
                let rule = try SiteEngineRule(profileID: row["profileID"], host: row["host"],
                    pathPrefix: path.isEmpty ? nil : path, engine: engine, reason: reason, createdAt: row["createdAt"])
                let seedDate = try Date.fetchOne(db,
                    sql: "SELECT completedAt FROM protectedEngineSeed WHERE profileID = ?", arguments: [rule.profileID])
                let isSeed = rule.reason == .protectedMedia && seedDate == rule.createdAt &&
                    Self.protectedMediaSeedSites.contains { $0.0 == rule.host && $0.1 == rule.pathPrefix }
                try SiteEngineRuleRecord(rule: rule,
                    modifiedAt: isSeed ? Date(timeIntervalSince1970: 0) : rule.createdAt).insert(db)
            }
            let migratedAt = Date.now
            for profileID in try String.fetchAll(db, sql: "SELECT profileID FROM protectedEngineSeed") {
                for (host, path) in Self.protectedMediaSeedSites {
                    let rule = try SiteEngineRule(profileID: profileID, host: host, pathPrefix: path,
                        engine: .webkit, reason: .protectedMedia, createdAt: migratedAt)
                    let deletion = SiteEngineRuleRecord(rule: rule, modifiedAt: migratedAt, deletedAt: migratedAt)
                    if try SiteEngineRuleRecord.fetchOne(db, key: deletion.id) == nil {
                        try deletion.insert(db)
                    }
                }
            }
            try createSyncTriggers(for: .siteEngineRule, in: db)
        }
        // Live folders (`LiveSource`) and folder icons sync with their item; how each refresh went stays here.
        migrator.registerMigration("v9-live-folders") { db in
            try db.alter(table: "sidebarItem") { t in
                t.add(column: "liveSource", .text)
                t.add(column: "icon", .text)
            }
            try db.create(table: "liveFolderState") { t in
                t.primaryKey("folderID", .text)
                t.column("lastRefreshAt", .datetime)
                t.column("lastError", .text)
                t.column("items", .text).notNull()
                t.column("repositories", .text).notNull()
                t.column("singleSignOn", .text).notNull()
            }
        }
        // Site rules (`SpaceRoute`): synced, ordered, first match wins. The Mac copies its #98 UserDefaults rules in
        // at launch (`importSpaceHostRules`). Which tab the user kept out of a rule's space stays on this device.
        migrator.registerMigration("v10-space-routes") { db in
            try db.create(table: "spaceRoute") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("spaceID", .text).notNull().indexed()
                t.column("host", .text).notNull()
                t.column("pathPrefix", .text)
                t.column("position", .double).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(table: "tabSpaceOverride") { t in
                t.primaryKey("tabID", .text)
                t.column("profileID", .text).notNull()
            }
            try createSyncTriggers(for: .spaceRoute, in: db)
        }
        // Page memory stays on this device: never synced (no sync triggers), never for private tabs. Pages read on
        // the iPhone reach it as `PageSummary` rows (v13), never as page memory.
        migrator.registerMigration("v11-page-memory") { db in
            try db.create(table: "pageMemory") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("spaceID", .text).indexed()
                t.column("url", .text).notNull()
                t.column("host", .text).notNull()
                t.column("title", .text).notNull()
                t.column("text", .text).notNull()
                t.column("contentHash", .text).notNull()
                t.column("language", .text)
                t.column("vector", .blob)
                t.column("capturedAt", .datetime).notNull()
                t.column("lastVisitedAt", .datetime).notNull().indexed()
                t.uniqueKey(["profileID", "url"])
            }
        }
        // Nullable, filled in the background after capture; never synced, like v11.
        migrator.registerMigration("v12-page-memory-summary") { db in
            try db.alter(table: "pageMemory") { t in t.add(column: "summary", .text) }
        }
        // Summaries of pages read on the iPhone (`PageSummary`), synced one way: iPhones write them, the Mac copies
        // each into its page memory (`syncedSummaryID`, `sourceDeviceID`), and deleting a summary deletes its copy.
        // Only adds: no existing row changes.
        migrator.registerMigration("v13-page-summary-sync") { db in
            try db.create(table: "pageSummary") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("deviceID", .text).notNull()
                t.column("url", .text).notNull()
                t.column("title", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("visitedAt", .datetime).notNull().indexed()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.uniqueKey(["profileID", "url"])
            }
            try db.alter(table: "pageMemory") { t in
                t.add(column: "syncedSummaryID", .text).indexed()
                t.add(column: "sourceDeviceID", .text)
            }
            try createPageSummaryUnprojectTrigger(in: db)
            try createSyncTriggers(for: .pageSummary, in: db)
        }
        // States of pages the user stayed on (`PageMemoryState`): a summary per change, appended, never overwritten.
        // Local only, like v11: no sync triggers. Only adds: no existing row changes.
        migrator.registerMigration("v14-page-memory-states") { db in
            try db.create(table: "pageMemoryState") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("spaceID", .text).indexed()
                t.column("url", .text).notNull()
                t.column("host", .text).notNull()
                t.column("title", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("contentHash", .text).notNull()
                t.column("factHash", .text).notNull()
                t.column("wordSignature", .blob).notNull()
                t.column("language", .text)
                t.column("vector", .blob)
                t.column("capturedAt", .datetime).notNull()
                t.column("lastSeenAt", .datetime).notNull().indexed()
                t.uniqueKey(["profileID", "url", "capturedAt"])
            }
        }
        // PLAN-23: `pageSummary` becomes the one summary database every device writes, an entry per page, capture
        // day and content (`PageSummary.identifier`), so (profileID, url) is no longer unique. Rebuilt as SQLite
        // documents: every row is copied into a table with no triggers yet, so nothing is queued for upload, then
        // the index and triggers come back. Also this install's device id (`localDevice`), local only: never synced.
        migrator.registerMigration("v15-page-summary-entries") { db in
            try db.create(table: "pageSummaryEntries") { t in
                t.primaryKey("id", .text)
                t.column("profileID", .text).notNull()
                t.column("deviceID", .text).notNull()
                t.column("url", .text).notNull()
                t.column("title", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("visitedAt", .datetime).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.execute(sql: """
                INSERT INTO pageSummaryEntries (id, profileID, deviceID, url, title, summary, visitedAt, modifiedAt,
                    deletedAt)
                SELECT id, profileID, deviceID, url, title, summary, visitedAt, modifiedAt, deletedAt FROM pageSummary;
                DROP TABLE pageSummary;
                ALTER TABLE pageSummaryEntries RENAME TO pageSummary;
                CREATE INDEX pageSummary_on_visitedAt ON pageSummary(visitedAt);
                CREATE INDEX pageSummary_on_profileID_url ON pageSummary(profileID, url);
                """)
            try createPageSummaryUnprojectTrigger(in: db)
            try createSyncTriggers(for: .pageSummary, in: db, queueingExistingRows: false)
            try db.create(table: "localDevice") { t in
                t.primaryKey("id", .integer)
                t.column("deviceID", .text).notNull()
            }
        }
        return migrator
    }

    /// A deleted summary's copy goes with it, and so does the summary text kept as its merge base (a delete only
    /// needs the record ID).
    private static func createPageSummaryUnprojectTrigger(in db: Database) throws {
        try db.execute(sql: """
            CREATE TRIGGER pageSummary_unproject AFTER DELETE ON pageSummary
            BEGIN
                DELETE FROM pageMemory WHERE syncedSummaryID = OLD.id;
                UPDATE syncRecordMeta SET base = NULL WHERE recordType = 'PageSummary' AND recordID = OLD.id;
            END;
            """)
    }

    /// Queues every local change to `type`'s table for upload (see `v3-sync`), and its existing rows unless
    /// `queueingExistingRows` is false (a table rebuilt in place).
    private static func createSyncTriggers(for type: SyncRecordType, in db: Database,
                                           queueingExistingRows: Bool = true) throws {
        let table = type.tableName, name = type.rawValue
        let enqueue = "INSERT OR REPLACE INTO syncPending(recordType, recordID, isDeletion)"
        try db.execute(sql: """
            CREATE TRIGGER sync_\(table)_insert AFTER INSERT ON \(table)
            WHEN NOT EXISTS (SELECT 1 FROM syncSuppress)
            BEGIN \(enqueue) VALUES ('\(name)', NEW.id, 0); END;
            CREATE TRIGGER sync_\(table)_update AFTER UPDATE ON \(table)
            WHEN NOT EXISTS (SELECT 1 FROM syncSuppress)
            BEGIN
                \(enqueue) SELECT '\(name)', OLD.id, 1 WHERE OLD.id IS NOT NEW.id;
                \(enqueue) VALUES ('\(name)', NEW.id, 0);
            END;
            CREATE TRIGGER sync_\(table)_delete AFTER DELETE ON \(table)
            WHEN NOT EXISTS (SELECT 1 FROM syncSuppress)
            BEGIN \(enqueue) VALUES ('\(name)', OLD.id, 1); END;
            """)
        guard queueingExistingRows else { return }
        try db.execute(sql: """
            INSERT INTO syncPending(recordType, recordID, isDeletion) SELECT '\(name)', id, 0 FROM \(table)
            """)
    }
}

// MARK: - Ordering

extension BoazStore {
    /// Siblings closer than this get renumbered: repeated midpoint inserts eventually run out of `Double` precision.
    public static let minimumPositionGap = 1e-9

    /// Renumbers the live children of `parentID` to 0, 1, 2… in their current order (ties broken by id) when two
    /// neighbours sit closer than `minimumPositionGap`, or always when `force` is set. The rewrite is an ordinary
    /// local edit, so sync propagates it. Returns whether anything was renumbered.
    @discardableResult
    public func rebalancePositions(inParent parentID: String, force: Bool = false, at date: Date = .now) throws -> Bool {
        try writer.write { db in try Self.rebalanceChildren(of: parentID, force: force, at: date, in: db) }
    }

    /// Same as `rebalancePositions(inParent:)` for the spaces of one profile.
    @discardableResult
    public func rebalanceSpacePositions(profileID: String, force: Bool = false, at date: Date = .now) throws -> Bool {
        try writer.write { db in try Self.rebalanceSpaces(of: profileID, force: force, at: date, in: db) }
    }

    static func rebalanceChildren(of parentID: String, force: Bool, at date: Date, in db: Database) throws -> Bool {
        let children = try SidebarItem
            .filter(Column("parentID") == parentID && Column("deletedAt") == nil)
            .order(Column("position"), Column("id")).fetchAll(db)
        guard let positions = evenPositions(children.map(\.position), force: force) else { return false }
        for (var child, position) in zip(children, positions) where child.position != position {
            child.position = position
            child.modifiedAt = date
            try child.update(db)
        }
        return true
    }

    static func rebalanceSpaces(of profileID: String, force: Bool, at date: Date, in db: Database) throws -> Bool {
        let spaces = try Space
            .filter(Column("profileID") == profileID && Column("deletedAt") == nil)
            .order(Column("position"), Column("id")).fetchAll(db)
        guard let positions = evenPositions(spaces.map(\.position), force: force) else { return false }
        for (var space, position) in zip(spaces, positions) where space.position != position {
            space.position = position
            space.modifiedAt = date
            try space.update(db)
        }
        return true
    }

    /// Folders moved into each other on two devices (A into B on one, B into A on the other) end up parented in a
    /// loop, hidden on every device with everything inside them. Walking up from each of `parents`, a loop is cut
    /// at its smallest id, the same row on every device, which moves to the end of its space's pinned section (or
    /// its profile's favorites). The move is a local edit, so sync propagates it.
    static func breakParentLoops(from parents: some Sequence<String>, at date: Date, in db: Database) throws {
        for start in parents {
            var seen = Set<String>(), next: String? = start
            while let id = next, !seen.contains(id), let item = try SidebarItem.fetchOne(db, key: id),
                  item.deletedAt == nil, item.kind != .container {
                seen.insert(id)
                next = item.parentID
            }
            guard let repeated = next, seen.contains(repeated) else { continue }
            var loop: [String] = [repeated], id = repeated
            while let parent = try SidebarItem.fetchOne(db, key: id)?.parentID, parent != repeated { loop.append(parent); id = parent }
            guard var cut = try SidebarItem.fetchOne(db, key: loop.min()!) else { continue }
            let live = Column("kind") == SidebarItem.Kind.container.rawValue && Column("deletedAt") == nil
            let section = cut.spaceID.map {
                Column("spaceID") == $0 && Column("containerKind") == SidebarItem.ContainerKind.pinned.rawValue
            } ?? (Column("profileID") == cut.profileID && Column("containerKind") == SidebarItem.ContainerKind.favorites.rawValue)
            guard let destination = try SidebarItem.filter(live && section).order(Column("id")).fetchOne(db) else { continue }
            cut.parentID = destination.id
            cut.position = (try Double.fetchOne(db, sql: "SELECT MAX(position) FROM sidebarItem WHERE parentID = ? AND deletedAt IS NULL",
                                                arguments: [destination.id]) ?? -1) + 1
            cut.modifiedAt = date
            try cut.update(db)
        }
    }

    /// 0, 1, 2… when renumbering is due, else nil. `positions` must be sorted.
    static func evenPositions(_ positions: [Double], force: Bool) -> [Double]? {
        let crowded = zip(positions, positions.dropFirst()).contains { !($1 - $0 >= minimumPositionGap) }
        guard force || crowded else { return nil }
        return positions.indices.map(Double.init)
    }
}

/// Everything the sidebar renders, excluding tombstones, in display order.
public struct Sidebar: Equatable, Sendable {
    public var profiles: [Profile]
    public var spaces: [Space]
    public var items: [SidebarItem] { didSet { index = Index(items) } }
    public var devices: [Device]
    private var index: Index

    /// Where each item is in `items`: a sidebar row looks up several on every redraw.
    private struct Index: Sendable {
        var byID: [String: Int] = [:]
        var children: [String: [Int]] = [:]

        init(_ items: [SidebarItem]) {
            byID.reserveCapacity(items.count)
            for (offset, item) in items.enumerated() {
                if byID[item.id] == nil { byID[item.id] = offset }
                if let parent = item.parentID { children[parent, default: []].append(offset) }
            }
        }
    }

    public static func == (a: Sidebar, b: Sidebar) -> Bool {
        a.items == b.items && a.spaces == b.spaces && a.profiles == b.profiles && a.devices == b.devices
    }

    public init(profiles: [Profile] = [], spaces: [Space] = [], items: [SidebarItem] = [], devices: [Device] = []) {
        self.profiles = profiles; self.spaces = spaces; self.items = items; self.devices = devices
        index = Index(items)
    }

    static func fetch(_ db: Database) throws -> Sidebar {
        Sidebar(
            profiles: try Profile.filter(Column("deletedAt") == nil).fetchAll(db),
            spaces: try Space.filter(Column("deletedAt") == nil).order(Column("position"), Column("id")).fetchAll(db),
            items: try SidebarItem.filter(Column("deletedAt") == nil).order(Column("position"), Column("id")).fetchAll(db),
            devices: try Device.filter(Column("deletedAt") == nil).order(Column("name"), Column("id")).fetchAll(db)
        )
    }

    /// A space's Today tabs as `deviceID` lists them: its own, plus those that recorded no device.
    public func todayTabs(in spaceID: String, onDevice deviceID: String) -> [SidebarItem] {
        guard let box = container(.unpinned, in: spaceID) else { return [] }
        return children(of: box.id).filter { $0.kind == .tab && ($0.deviceID == nil || $0.deviceID == deviceID) }
    }

    /// An iPhone's mobile stack: its tabs (`SidebarItem.isMobileTab`), most recently used first.
    public func mobileTabs(onDevice deviceID: String) -> [SidebarItem] {
        items.filter { $0.isMobileTab && $0.deviceID == deviceID }
            .sorted { ($0.lastActiveAt ?? $0.createdAt, $0.id) > ($1.lastActiveAt ?? $1.createdAt, $1.id) }
    }

    public func item(_ id: String) -> SidebarItem? { index.byID[id].map { items[$0] } }

    public func children(of parentID: String) -> [SidebarItem] {
        (index.children[parentID] ?? []).map { items[$0] }
    }

    /// Whether `other` would show the same: the order of items under different parents doesn't count, nor does the part
    /// of a date the library doesn't keep.
    public func shows(_ other: Sidebar) -> Bool {
        items.count == other.items.count && spaces == other.spaces && profiles == other.profiles && devices == other.devices
            && items.allSatisfy { item in other.item(item.id).map { item.isSame(as: $0) } ?? false }
    }

    public func container(_ kind: SidebarItem.ContainerKind, in spaceID: String) -> SidebarItem? {
        items.first { $0.kind == .container && $0.containerKind == kind && $0.spaceID == spaceID }
    }

    /// Position that places a new child after the existing ones.
    public func nextPosition(in parentID: String) -> Double {
        (children(of: parentID).map(\.position).max() ?? -1) + 1
    }

    /// Inserts or replaces an item locally, so the UI reflects a write before the observation fires.
    public mutating func upsert(_ item: SidebarItem) { upsert([item]) }

    public mutating func upsert(_ changed: [SidebarItem]) {
        var items = items
        for item in changed {
            items.removeAll { $0.id == item.id }
            guard item.deletedAt == nil else { continue }
            // In the snapshot's order (position, then id), so a tab sharing its position with others stays where it was.
            let index = items.firstIndex { $0.parentID == item.parentID && ($0.position, $0.id) > (item.position, item.id) }
                ?? items.endIndex
            items.insert(item, at: index)
        }
        self.items = items
    }

    public func favoritesContainer(profileID: String) -> SidebarItem? {
        items.first { $0.containerKind == .favorites && $0.profileID == profileID }
    }

    public func favorites(profileID: String) -> [SidebarItem] {
        guard let container = items.first(where: { $0.containerKind == .favorites && $0.profileID == profileID })
        else { return [] }
        return children(of: container.id)
    }
}
