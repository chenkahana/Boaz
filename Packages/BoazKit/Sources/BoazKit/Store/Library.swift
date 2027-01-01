import Foundation
import GRDB

/// A page visit. Local only: history is never synced.
public struct HistoryVisit: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: String
    public var profileID: String
    public var url: URL
    public var title: String?
    public var visitedAt: Date

    public static let databaseTableName = "historyVisit"

    /// Whether the title or address contains `query`, as the history search matches it.
    public func matches(_ query: String) -> Bool {
        url.absoluteString.localizedCaseInsensitiveContains(query) || title?.localizedCaseInsensitiveContains(query) == true
    }
}

extension URL {
    /// Whether both are the same page, as history counts pages: a jump to a `#fragment` stays on it.
    public func isSamePage(as other: URL) -> Bool {
        func page(_ url: URL) -> Substring { url.absoluteString.prefix { $0 != "#" } }
        return page(self) == page(other)
    }
}

extension ArchiveItem {
    /// Whether the title or address contains `query`, as the archive search matches it.
    public func matches(_ query: String) -> Bool {
        url.absoluteString.localizedCaseInsensitiveContains(query) || title?.localizedCaseInsensitiveContains(query) == true
    }
}

/// What archiving a tab did.
public enum ArchiveOutcome: Sendable {
    /// The tab went to the archive. `item` is its entry, which a tab without an address doesn't get.
    case archived(ArchiveItem?)
    /// It was archived already (a close racing the stale-tab sweep, say), so nothing changed.
    case alreadyArchived

    /// The new archive entry, if any.
    public var item: ArchiveItem? {
        if case .archived(let item) = self { item } else { nil }
    }
}

extension BoazStore {
    // MARK: History

    /// Records a visit. Repeated loads of the same URL in the same profile within ten minutes update the existing visit. Queued like
    /// `saveInBackground`, so navigating never waits on the database.
    public func recordVisit(profileID: String, url: URL, title: String?, at date: Date = .now) {
        writeInBackground { db in
            if var last = try HistoryVisit
                .filter(Column("profileID") == profileID && Column("visitedAt") > date.addingTimeInterval(-600))
                .order(Column("visitedAt").desc).fetchOne(db), last.url == url {
                if let title, !title.isEmpty { last.title = title }
                last.visitedAt = date
                try last.update(db)
            } else {
                try HistoryVisit(id: UUID().uuidString, profileID: profileID, url: url, title: title, visitedAt: date)
                    .insert(db)
            }
        }
    }

    /// Names the profile's latest visit to `url` with the title its page reported after the visit was recorded.
    /// Never adds a visit. Queued in turn with `recordVisit`.
    public func updateVisitTitle(_ title: String, for url: URL, profileID: String) {
        writeInBackground { db in
            guard var visit = try HistoryVisit.filter(Column("url") == url && Column("profileID") == profileID)
                    .order(Column("visitedAt").desc).fetchOne(db),
                  visit.title != title else { return }
            visit.title = title
            try visit.update(db)
        }
    }

    /// Most recent visits, newest first, optionally filtered by title or address. Searching scans the whole
    /// history, so it runs on the database's queue, never the caller's.
    public func history(matching query: String = "", limit: Int = 300) async throws -> [HistoryVisit] {
        let request = Self.historyRequest(matching: query, limit: limit)
        return try await writer.read { db in try request.fetchAll(db) }
    }

    /// `history(matching:limit:)`, again after every committed change to the history.
    public func historyUpdates(matching query: String = "", limit: Int = 300) -> AsyncValueObservation<[HistoryVisit]> {
        let request = Self.historyRequest(matching: query, limit: limit)
        return ValueObservation.tracking { db in try request.fetchAll(db) }.removeDuplicates().values(in: writer)
    }

    private static func historyRequest(matching query: String, limit: Int) -> QueryInterfaceRequest<HistoryVisit> {
        let request = HistoryVisit.order(Column("visitedAt").desc).limit(limit)
        guard !query.isEmpty else { return request }
        let pattern = containsPattern(query)
        return request.filter(Column("url").like(pattern, escape: "\\") || Column("title").like(pattern, escape: "\\"))
    }

    /// One entry per address, most recently visited first, for search suggestions. Runs on the database's queue.
    /// Reads from the newest visit back and stops at `limit` addresses: grouping them in SQL reads the whole history.
    public func historySuggestions(matching query: String, limit: Int = 5) async throws -> [HistoryVisit] {
        guard !query.isEmpty else { return [] }
        let pattern = Self.containsPattern(query)
        return try await writer.read { db in
            let visits = try HistoryVisit.fetchCursor(db, sql: """
                SELECT * FROM historyVisit WHERE url LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\'
                ORDER BY visitedAt DESC
                """, arguments: [pattern, pattern])
            var found: [HistoryVisit] = []
            while found.count < limit, let visit = try visits.next() {
                if !found.contains(where: { $0.url == visit.url }) { found.append(visit) }
            }
            return found
        }
    }

    /// One entry per address in `profileID`'s history whose title or address contains any of `terms`, best match
    /// first: a title hit counts 3, an address hit 2, then the most recent visit. Never reads another profile;
    /// `profileID` nil reads every profile but Incognito. Only visits from `since` on, when given.
    public func historyCandidates(profileID: String?, terms: [String], since: Date? = nil,
                                  limit: Int = 20) async throws -> [HistoryVisit] {
        guard !terms.isEmpty else { return [] }
        let patterns = terms.map(Self.containsPattern)
        let score = patterns.map { _ in "3 * (IFNULL(title, '') LIKE ? ESCAPE '\\') + 2 * (url LIKE ? ESCAPE '\\')" }
            .joined(separator: " + ")
        let match = patterns.map { _ in "title LIKE ? ESCAPE '\\' OR url LIKE ? ESCAPE '\\'" }
            .joined(separator: " OR ")
        let pairs = patterns.flatMap { [$0, $0] }
        let profile: StatementArguments = [profileID, profileID, PageMemoryPolicy.privateProfileID, since, since]
        let arguments = StatementArguments(pairs) + profile + StatementArguments(pairs)
        return try await writer.read { db in
            try HistoryVisit.fetchAll(db, sql: """
                SELECT id, profileID, url, title, MAX(visitedAt) AS visitedAt, \(score) AS score FROM historyVisit
                WHERE (profileID = ? OR (? IS NULL AND profileID != ?)) AND (? IS NULL OR visitedAt >= ?)
                  AND (\(match))
                GROUP BY url ORDER BY score DESC, visitedAt DESC LIMIT \(max(1, limit))
                """, arguments: arguments)
        }
    }

    /// The profile's most recent visits, one entry per address, newest first, limited to `since`..<`until` when
    /// given. Backs "which tabs did I close" (`AskHistoryListing`): the caller filters out whatever is open now.
    /// Never reads another profile; `profileID` nil reads every profile but Incognito.
    public func recentHistory(profileID: String?, since: Date? = nil, until: Date? = nil,
                              limit: Int = 50) async throws -> [HistoryVisit] {
        try await writer.read { db in
            try HistoryVisit.fetchAll(db, sql: """
                SELECT id, profileID, url, title, MAX(visitedAt) AS visitedAt FROM historyVisit
                WHERE (profileID = ? OR (? IS NULL AND profileID != ?))
                  AND (? IS NULL OR visitedAt >= ?) AND (? IS NULL OR visitedAt < ?)
                GROUP BY url ORDER BY visitedAt DESC LIMIT ?
                """, arguments: [profileID, profileID, PageMemoryPolicy.privateProfileID, since, since, until, until,
                                 max(1, limit)])
        }
    }

    /// A LIKE pattern for text containing `query`, with `%` and `_` in it matched as themselves.
    private static func containsPattern(_ query: String) -> String {
        let escaped = query.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    public func clearHistory() throws {
        _ = try writer.write { db in try HistoryVisit.deleteAll(db) }
    }

    /// Deletes the visits `deletion` names, and what page memory kept of those pages on this device: Ask reads both.
    /// Pages read on other devices stay.
    public func deleteHistory(_ deletion: HistoryDeletion) async throws {
        try await writer.write { db in
            for (table, date, own) in [("historyVisit", "visitedAt", ""), ("pageMemoryState", "lastSeenAt", ""),
                                       ("pageMemory", "lastVisitedAt", " AND syncedSummaryID IS NULL"),
                                       ("pageSummary", "visitedAt",
                                        " AND deviceID = (SELECT deviceID FROM localDevice WHERE id = 1)")] {
                let delete = "DELETE FROM \(table) WHERE profileID = ?\(own)"
                // Addresses are stored as `URL` spells them ("|" as "%7C"), in page memory without the fragment.
                func stored(_ urls: Set<String>) -> Set<String> {
                    let urls = urls.compactMap { URL(string: $0) }
                    return Set((table == "historyVisit" ? urls : urls.map(Self.normalizedPageURL)).map(\.absoluteString))
                }
                for url in stored(deletion.urls) {
                    try db.execute(sql: delete + " AND url = ?", arguments: [deletion.profileID, url])
                }
                guard let range = deletion.range else { continue }
                // Open ends stay out of the query: dates are stored as text, which can't hold them.
                let from = range.lowerBound.timeIntervalSince1970.isFinite ? range.lowerBound : nil
                let to = range.upperBound.timeIntervalSince1970.isFinite ? range.upperBound : nil
                let within = " AND (? IS NULL OR \(date) >= ?) AND (? IS NULL OR \(date) < ?)"
                let arguments: StatementArguments = [deletion.profileID, from, from, to, to]
                if let urls = deletion.rangeURLs {
                    for url in stored(urls) { try db.execute(sql: delete + within + " AND url = ?", arguments: arguments + [url]) }
                } else {
                    try db.execute(sql: delete + within, arguments: arguments)
                }
            }
        }
        // Deleted text doesn't linger in `boaz.sqlite-wal`.
        try await writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    }

    // MARK: Archive

    /// Archived tabs whose title or address contains `query`, newest first. Covers the whole archive, not only the
    /// newest entries `archivedItems` lists, so it runs on the database's queue.
    public func archivedItems(matching query: String, limit: Int = 500) async throws -> [ArchiveItem] {
        let pattern = Self.containsPattern(query)
        return try await writer.read { db in
            try ArchiveItem.filter(Column("deletedAt") == nil)
                .filter(Column("url").like(pattern, escape: "\\") || Column("title").like(pattern, escape: "\\"))
                .order(Column("archivedAt").desc).limit(limit).fetchAll(db)
        }
    }

    public func archivedItems(limit: Int = 500) throws -> [ArchiveItem] {
        try writer.read { db in
            try ArchiveItem.filter(Column("deletedAt") == nil)
                .order(Column("archivedAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// Moves a tab into the archive: tombstones the tab and records an archive item, atomically.
    @discardableResult
    public func archive(_ tab: SidebarItem, reason: String, at date: Date = .now) throws -> ArchiveOutcome {
        try writer.write { db in try Self.archive(tab, reason: reason, at: date, in: db) }
    }

    /// Archives several tabs, and saves `others` (such as the folders they leave empty), in one transaction, so
    /// the sidebar observation sees one change however many tabs go.
    @discardableResult
    public func archive(_ tabs: [SidebarItem], reason: String, saving others: [SidebarItem] = [],
                        at date: Date = .now) throws -> [ArchiveOutcome] {
        try writer.write { db in
            for record in others { try record.save(db) }
            return try tabs.map { try Self.archive($0, reason: reason, at: date, in: db) }
        }
    }

    /// Archives Today tabs that haven't been active for `interval`. Pinned and favorite tabs are never archived.
    /// Only `deviceID`'s tabs (and those that recorded no device) go: another device sweeps its own. An iPhone's
    /// mobile stack (`SidebarItem.isMobileTab`) is swept the same way.
    @discardableResult
    /// Runs on the database's queue: a backlog of thousands of tabs takes ~150 ms.
    public func archiveStaleTabs(olderThan interval: TimeInterval, onDevice deviceID: String,
                                 now: Date = .now) async throws -> Int {
        let cutoff = now.addingTimeInterval(-interval)
        return try await writer.write { db in
            let staleMobile = try SidebarItem
                .filter(Column("kind") == SidebarItem.Kind.tab.rawValue)
                .filter(Column("spaceID") == nil && Column("parentID") == nil && Column("deviceID") == deviceID)
                .filter(Column("deletedAt") == nil)
                .filter(SQL(sql: "COALESCE(lastActiveAt, createdAt) < ?", arguments: [cutoff]))
                .fetchAll(db)
            let todayContainers = try SidebarItem
                .filter(Column("kind") == SidebarItem.Kind.container.rawValue)
                .filter(Column("containerKind") == SidebarItem.ContainerKind.unpinned.rawValue)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db).map(\.id)
            // Tabs in Today's folders (Tidy Tabs) are Today tabs too.
            let todayFolders = try SidebarItem
                .filter(todayContainers.contains(Column("parentID")))
                .filter(Column("kind") == SidebarItem.Kind.folder.rawValue)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db).map(\.id)
            let stale = try SidebarItem
                .filter((todayContainers + todayFolders).contains(Column("parentID")))
                .filter(Column("kind") == SidebarItem.Kind.tab.rawValue)
                .filter(Column("deletedAt") == nil)
                .filter(Column("deviceID") == nil || Column("deviceID") == deviceID)
                .filter(SQL(sql: "COALESCE(lastActiveAt, createdAt) < ?", arguments: [cutoff]))
                .fetchAll(db) + staleMobile
            for tab in stale { try Self.archive(tab, reason: "autoArchived", at: now, in: db) }
            // A group the sweep emptied goes with its last tab; one already empty (made by hand, awaiting tabs) stays,
            // and so does another device's.
            for id in Set(stale.compactMap(\.parentID)).intersection(todayFolders) {
                guard var group = try SidebarItem.fetchOne(db, key: id),
                      group.deviceID == nil || group.deviceID == deviceID,
                      try SidebarItem.filter(Column("parentID") == id && Column("deletedAt") == nil).fetchCount(db) == 0
                else { continue }
                group.deletedAt = now
                group.modifiedAt = now
                try group.save(db)
            }
            return stale.count
        }
    }

    /// Moves `deviceID`'s Today tabs out of their spaces into its mobile stack (`SidebarItem.isMobileTab`), for an
    /// iPhone whose tabs were filed under a space's Today before 0.2.4. Nothing to move after that, so it is cheap
    /// to run at every launch. The moves are ordinary local edits, so sync carries them; a Mac that hid the tabs as
    /// another device's goes on hiding them. Returns how many moved.
    @discardableResult
    public func adoptMobileStack(deviceID: String, at date: Date = .now) async throws -> Int {
        try await writer.write { db in
            // Only tabs under a Today container (or a folder in one): a pinned tab stays the space's.
            let groups = try SidebarItem.filter(Column("kind") != SidebarItem.Kind.tab.rawValue)
                .filter(Column("deletedAt") == nil).fetchAll(db)
            var today = Set(groups.filter { $0.kind == .container && $0.containerKind == .unpinned }.map(\.id))
            while case let more = groups.filter({ $0.kind == .folder && !today.contains($0.id)
                                                   && $0.parentID.map(today.contains) == true }), !more.isEmpty {
                today.formUnion(more.map(\.id))
            }
            let filed = try SidebarItem
                .filter(Column("kind") == SidebarItem.Kind.tab.rawValue && Column("deviceID") == deviceID)
                .filter(today.contains(Column("parentID")))
                .filter(Column("deletedAt") == nil)
                .fetchAll(db)
            for var tab in filed {
                tab.spaceID = nil
                tab.parentID = nil
                tab.modifiedAt = date
                try tab.update(db)
            }
            return filed.count
        }
    }

    public func removeFromArchive(_ id: String, at date: Date = .now) throws {
        try writer.write { db in
            guard var item = try ArchiveItem.fetchOne(db, key: id) else { return }
            item.deletedAt = date
            item.modifiedAt = date
            try item.update(db)
        }
    }

    public func clearArchive(at date: Date = .now) throws {
        try writer.write { db in
            try ArchiveItem.filter(Column("deletedAt") == nil)
                .updateAll(db, Column("deletedAt").set(to: date), Column("modifiedAt").set(to: date))
        }
    }

    static func archive(_ tab: SidebarItem, reason: String, entryID: String = UUID().uuidString, at date: Date,
                        in db: Database) throws -> ArchiveOutcome {
        // One archive entry is enough.
        guard try SidebarItem.fetchOne(db, key: tab.id)?.deletedAt == nil else { return .alreadyArchived }
        var tab = tab
        tab.deletedAt = date
        tab.modifiedAt = date
        try tab.save(db)
        guard let url = tab.url else { return .archived(nil) }
        let item = ArchiveItem(id: entryID, profileID: tab.profileID, spaceID: tab.spaceID,
                               title: tab.title, url: url, archivedAt: date, reason: reason, modifiedAt: date)
        try item.save(db)
        return .archived(item)
    }
}

/// What a person deleted from one profile's history: every visit of `urls`, and the visits in `range`, only those of
/// `rangeURLs` when given.
public struct HistoryDeletion: Sendable {
    public var profileID: String
    public var urls: Set<String>
    public var range: Range<Date>?
    public var rangeURLs: Set<String>?

    public init(profileID: String, urls: Set<String> = [], range: Range<Date>? = nil, rangeURLs: Set<String>? = nil) {
        self.profileID = profileID; self.urls = urls; self.range = range; self.rangeURLs = rangeURLs
    }

    /// Tells whether an open page is one of those deleted. A jump to a `#fragment` stays on the page, as page memory
    /// keeps it.
    public func pageMatcher() -> (URL) -> Bool {
        if range != nil, rangeURLs == nil { return { _ in true } }
        let deleted = urls.union(range == nil ? [] : rangeURLs ?? [])
        let pages = Set(deleted.compactMap { URL(string: $0).map(BoazStore.normalizedPageURL)?.absoluteString })
        return { pages.contains(BoazStore.normalizedPageURL($0).absoluteString) }
    }
}
