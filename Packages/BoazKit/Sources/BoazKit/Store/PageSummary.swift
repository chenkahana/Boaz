import CryptoKit
import Foundation
import GRDB

/// One entry of the synced summary database: a short summary of one state of a page a device kept
/// (`PageMemoryState`), synced so Ask on every device knows the pages read on all of them, across spaces. The only
/// piece of reading that leaves a device: address, title, a 2–3 sentence summary and when it was last seen, all
/// encrypted (only the profile and device ids are plain). Never the page's text, vectors, content hash or space,
/// never Incognito. Each device writes only its own entries (`deviceID`) and copies the others' into its page memory;
/// every device deletes entries once they expire. Hard deletes only: `deletedAt` stays nil.
public struct PageSummary: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "pageSummary"

    public let id: String
    public var profileID: String
    /// The `Device.id` of the device that read the page.
    public var deviceID: String
    public var url: URL
    public var title: String
    public var summary: String
    /// The last time this content was seen.
    public var visitedAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?

    /// Normalizes `url` (fragment stripped) and clips `title` and `summary` to the synced limits. The id is the
    /// fingerprint of the page, the device, the UTC day its content was first captured (`capturedAt`) and that
    /// content (`contentHash`, a `PageMemoryStateFingerprint.textHash`).
    public init(profileID: String, deviceID: String, url: URL, title: String, summary: String,
                visitedAt: Date, modifiedAt: Date, capturedAt: Date, contentHash: String) {
        let url = BoazStore.normalizedPageURL(url)
        self.init(id: Self.identifier(profileID: profileID, deviceID: deviceID, url: url,
                                      captureDay: Self.captureDay(capturedAt), contentHash: contentHash),
                  profileID: profileID, deviceID: deviceID, url: url, title: title, summary: summary,
                  visitedAt: visitedAt, modifiedAt: modifiedAt)
    }

    /// The entry of a page state this device kept, last seen at the state's `lastSeenAt`.
    public init(of state: PageMemoryState, deviceID: String, modifiedAt: Date) {
        self.init(profileID: state.profileID, deviceID: deviceID, url: state.url, title: state.title,
                  summary: state.summary, visitedAt: state.lastSeenAt, modifiedAt: modifiedAt,
                  capturedAt: state.capturedAt, contentHash: state.contentHash)
    }

    /// An entry under a name that can't be recomputed here (one received from another device).
    init(id: String, profileID: String, deviceID: String, url: URL, title: String, summary: String,
         visitedAt: Date, modifiedAt: Date) {
        self.id = id
        self.profileID = profileID; self.deviceID = deviceID; self.url = BoazStore.normalizedPageURL(url)
        self.title = String(title.prefix(PageSummaryPolicy.maxTitle))
        self.summary = Self.clipped(summary)
        self.visitedAt = visitedAt; self.modifiedAt = modifiedAt; self.deletedAt = nil
    }

    /// "PageSummary/2", then `profileID`, `deviceID`, the url, the capture day and the content hash, each prefixed
    /// by its UTF-8 byte count, hashed (as `SpaceRoute`): the record name shows neither the address, the date nor
    /// the content. Same page, same content, same day on one device is one entry; every entry has one writer.
    static func identifier(profileID: String, deviceID: String, url: URL, captureDay: String,
                           contentHash: String) -> String {
        var bytes = Data("PageSummary/2".utf8)
        for field in [profileID, deviceID, url.absoluteString, captureDay, contentHash] {
            let encoded = Data(field.utf8)
            withUnsafeBytes(of: UInt64(encoded.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(encoded)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// The UTC calendar day of `date`, as `yyyy-MM-dd`.
    static func captureDay(_ date: Date) -> String {
        let day = utcCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// Gregorian in UTC, so a capture day is the same on every device.
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Whether `id` can be an entry's name: SHA-256 as 64 lowercase hex digits (both the fingerprint and the
    /// profile-and-address name of earlier builds).
    static func isWellFormedID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// At most `maxSummary` characters, cut after the last sentence that fits, else at the last word boundary.
    static func clipped(_ summary: String) -> String {
        guard summary.count > PageSummaryPolicy.maxSummary else { return summary }
        let window = summary.prefix(PageSummaryPolicy.maxSummary)
        if let end = window.lastIndex(where: { ".!?。".contains($0) }) { return String(window[...end]) }
        if let space = window.lastIndex(where: \.isWhitespace) { return String(window[..<space]) }
        return String(window)
    }
}

public enum PageSummaryPolicy {
    public static let retentionDays = 90
    /// Per profile, of one device's own entries.
    public static let maxPerProfile = 10_000
    public static let maxSummary = 600
    public static let maxTitle = 300
    /// Unchanged content seen again moves its entry's `visitedAt` at most once a day.
    public static let rewriteAfter: TimeInterval = 24 * 3600
    /// A newer state of a page replaces that day's entry at most once an hour.
    public static let replaceAfter: TimeInterval = 3600
}

/// At most `limit` on-device model summaries per `window`; past that, callers use the extractive summary. Page
/// summaries are on by default, so this keeps the model's energy cost bounded however fast pages are read.
public struct SummaryRateLimit: Sendable {
    public let limit: Int
    public let window: TimeInterval
    private var starts: [Date] = []

    public init(limit: Int = PageSummaryPolicy.modelSummariesPerWindow,
                window: TimeInterval = PageSummaryPolicy.modelSummaryWindow) {
        self.limit = limit; self.window = window
    }

    /// Whether one more model summary fits now; counts it if so.
    public mutating func take(at now: Date = .now) -> Bool {
        starts.removeAll { now.timeIntervalSince($0) >= window }
        guard starts.count < limit else { return false }
        starts.append(now)
        return true
    }
}

extension PageSummaryPolicy {
    public static let modelSummariesPerWindow = 20
    public static let modelSummaryWindow: TimeInterval = 10 * 60
}

// MARK: - Store

extension BoazStore {
    /// Writes this device's entry for `state` (design §1): one entry per page per capture day per device. A newer
    /// state of the page on the same day replaces that day's entry, at most once an hour (`replaceAfter`); a state
    /// held back by that hour is written at the page's next touch or state. Unchanged content seen again moves its
    /// entry's `visitedAt` at most once a day (`rewriteAfter`). Writes nothing once the state is gone (forgotten
    /// since the caller read it). Throws `PageMemoryError.privateProfile` for Incognito. Returns whether anything
    /// was written.
    @discardableResult
    public func syncPageSummary(of state: PageMemoryState, deviceID: String, now: Date = .now) async throws -> Bool {
        guard state.profileID != PageMemoryPolicy.privateProfileID else { throw PageMemoryError.privateProfile }
        let entry = PageSummary(of: state, deviceID: deviceID, modifiedAt: now)
        let day = PageSummary.captureDay(state.capturedAt)
        return try await writer.write { db in
            guard try PageMemoryState.exists(db, key: state.id) else { return false }
            if var existing = try PageSummary.fetchOne(db, key: entry.id) {
                guard entry.visitedAt > existing.visitedAt,
                      now.timeIntervalSince(existing.modifiedAt) >= PageSummaryPolicy.rewriteAfter else { return false }
                existing.visitedAt = entry.visitedAt
                existing.title = entry.title
                existing.modifiedAt = now
                try existing.update(db)
                return true
            }
            // That day's entry, if this device wrote one: the fingerprint of another state of the page that day.
            let sameDay = try PageMemoryState
                .filter(Column("profileID") == state.profileID && Column("url") == entry.url.absoluteString)
                .fetchAll(db)
                .filter { $0.id != state.id && PageSummary.captureDay($0.capturedAt) == day }
                .map { PageSummary(of: $0, deviceID: deviceID, modifiedAt: now).id }
            let replaced = try PageSummary.filter(keys: sameDay).fetchAll(db)
            if replaced.contains(where: { now.timeIntervalSince($0.modifiedAt) < PageSummaryPolicy.replaceAfter }) {
                return false
            }
            try PageSummary.deleteAll(db, keys: replaced.map(\.id))
            try entry.insert(db)
            return true
        }
    }

    /// This install's `Device.id`, set at launch (`setLocalDeviceID`). Local only: never synced.
    public func localDeviceID() async throws -> String? {
        try await writer.read { db in try Self.localDeviceID(db) }
    }

    /// Records this install's `Device.id`, before any write queued after it (so before the first sync applies a
    /// deletion). A server deletion of one of its own entries forgets the page here (`applyServerChanges`).
    public func setLocalDeviceID(_ deviceID: String) {
        writeInBackground { db in
            try db.execute(sql: "INSERT OR REPLACE INTO localDevice(id, deviceID) VALUES (1, ?)", arguments: [deviceID])
        }
    }

    static func localDeviceID(_ db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT deviceID FROM localDevice WHERE id = 1")
    }

    /// A server deletion of this device's own entry still within retention (so not an expiry, even with a day of
    /// clock skew) means another device forgot the page: no device deletes another's entries any other way (caps
    /// count only their own). Its states here and this device's own page-memory row go too, so they can't make the
    /// entry again. The age is the server's (the last copy synced), so a visit bump still unsent doesn't turn
    /// another device's expiry into a forget. Nothing is forgotten for an entry already gone here (this device's
    /// own deletion, replayed), or re-made here and unsent with no server copy known. Runs inside
    /// `applyServerChanges`, before the entry is deleted. Returns whether anything was forgotten.
    static func forgetPageForgottenElsewhere(entryID: String, in db: Database, now: Date) throws -> Bool {
        guard let deviceID = try localDeviceID(db), let entry = try PageSummary.fetchOne(db, key: entryID),
              entry.deviceID == deviceID else { return false }
        let key: [String: any DatabaseValueConvertible] = ["recordType": SyncRecordType.pageSummary.rawValue,
                                                            "recordID": entryID]
        let server = try SyncRecordMeta.fetchOne(db, key: key)?.base
            .flatMap { try? JSONDecoder().decode(PageSummary.self, from: $0) }
        if server == nil, try SyncPendingChange.filter(key: key).filter(Column("isDeletion") == false).fetchCount(db) > 0 {
            return false
        }
        guard (server ?? entry).visitedAt
                >= now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays - 1) * 86_400) else { return false }
        let page: StatementArguments = [entry.profileID, entry.url.absoluteString]
        try db.execute(sql: "DELETE FROM pageMemoryState WHERE profileID = ? AND url = ?", arguments: page)
        try db.execute(sql: """
            DELETE FROM pageMemory WHERE profileID = ? AND url = ? AND syncedSummaryID IS NULL
            """, arguments: page)
        return true
    }

    /// Retention, the same on every device whatever its local picker says: deletes entries last seen more than
    /// `PageSummaryPolicy.retentionDays` ago, those of deleted profiles, and this device's own oldest beyond the cap
    /// (per profile; another device's entries are bounded by that device's cap and the expiry, never deleted by
    /// this one's). Ordinary deletes, so they leave iCloud and every device too (the earliest device to expire one
    /// deletes it). An entry whose profile hasn't reached this device yet stays: the expiry and the cap bound it.
    @discardableResult
    public func purgePageSummaries(now: Date = .now) async throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400)
        return try await writer.write { db in
            var deleted = try PageSummary.filter(Column("visitedAt") < cutoff).deleteAll(db)
            try db.execute(sql: """
                DELETE FROM pageSummary WHERE profileID IN (SELECT id FROM profile WHERE deletedAt IS NOT NULL)
                """)
            deleted += db.changesCount
            guard let deviceID = try Self.localDeviceID(db) else { return deleted }
            for profileID in try String.fetchAll(db, sql: """
                SELECT DISTINCT profileID FROM pageSummary WHERE deviceID = ?
                """, arguments: [deviceID]) {
                let own = PageSummary.filter(Column("profileID") == profileID && Column("deviceID") == deviceID)
                let excess = try own.fetchCount(db) - PageSummaryPolicy.maxPerProfile
                guard excess > 0 else { continue }
                let oldest = try String.fetchAll(db, own.select(Column("id")).order(Column("visitedAt")).limit(excess))
                deleted += try PageSummary.deleteAll(db, keys: oldest)
            }
            return deleted
        }
    }

    /// Deletes the summaries read on `deviceID` (every summary when nil), everywhere, then VACUUM and checkpoints
    /// the WAL, so their text doesn't linger in free pages or in `boaz.sqlite-wal`. Prefer
    /// `PageMemoryRetrieval.forgetSyncedSummaries()`, which also clears its vector cache.
    public func forgetPageSummaries(deviceID: String?) async throws {
        _ = try await writer.write { db in
            try (deviceID.map { PageSummary.filter(Column("deviceID") == $0) } ?? PageSummary.all()).deleteAll(db)
        }
        try await vacuumForgottenText()
    }

    /// Deletes, everywhere, the summaries read on every device but `deviceID` (then VACUUM, as above).
    func forgetPageSummaries(notFrom deviceID: String) async throws {
        _ = try await writer.write { db in try PageSummary.filter(Column("deviceID") != deviceID).deleteAll(db) }
        try await vacuumForgottenText()
    }

    /// This device's states, its own page-memory rows and its entries (everywhere); copies of other devices' pages
    /// stay. Then VACUUM, as above.
    func forgetPagesRead(on deviceID: String) async throws {
        _ = try await writer.write { db in
            _ = try PageMemoryState.deleteAll(db)
            _ = try PageMemory.filter(Column("syncedSummaryID") == nil).deleteAll(db)
            try PageSummary.filter(Column("deviceID") == deviceID).deleteAll(db)
        }
        try await vacuumForgottenText()
    }

    /// Deletes, everywhere, the summaries `matching` picks (then VACUUM, as above).
    func forgetPageSummaries(matching: @escaping @Sendable (PageSummary) -> Bool) async throws {
        _ = try await writer.write { db in
            try PageSummary.deleteAll(db, keys: try PageSummary.fetchAll(db).filter(matching).map(\.id))
        }
        try await vacuumForgottenText()
    }

    func vacuumForgottenText() async throws {
        try await writer.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    public func pageSummaryCount(deviceID: String?) async throws -> Int {
        try await writer.read { db in
            try (deviceID.map { PageSummary.filter(Column("deviceID") == $0) } ?? PageSummary.all()).fetchCount(db)
        }
    }

    /// Emits after every commit that changes the summaries (synced in, purged, forgotten).
    public func pageSummaryUpdates() -> AsyncValueObservation<Int> {
        ValueObservation.tracking { db in try PageSummary.fetchCount(db) }.values(in: writer)
    }

    /// Other devices' entries this device's page memory doesn't reflect yet, the newest of each page only: no row
    /// for the page, a row last visited before the entry's visit, or a copy of another entry or of an older summary.
    /// Never `deviceID`'s own (its states are already here), never one last seen before `cutoff` (skipped, not
    /// deleted, so it isn't picked again). Newest first. Only those of live profiles: one whose profile hasn't
    /// arrived yet waits without holding back newer ones.
    func pageSummariesToProject(excludingDeviceID deviceID: String?, cutoff: Date, limit: Int) async throws
        -> [PageSummary] {
        try await writer.read { db in
            try PageSummary.fetchAll(db, sql: """
                SELECT ps.* FROM pageSummary ps
                JOIN profile p ON p.id = ps.profileID AND p.deletedAt IS NULL
                LEFT JOIN pageMemory pm ON pm.profileID = ps.profileID AND pm.url = ps.url
                WHERE ps.deviceID IS NOT ? AND ps.visitedAt >= ?
                  AND NOT EXISTS (
                      SELECT 1 FROM pageSummary newer
                      WHERE newer.profileID = ps.profileID AND newer.url = ps.url AND newer.deviceID IS NOT ?
                        AND (newer.visitedAt > ps.visitedAt OR (newer.visitedAt = ps.visitedAt AND newer.id > ps.id)))
                  AND (pm.id IS NULL OR pm.lastVisitedAt < ps.visitedAt
                       OR (pm.syncedSummaryID IS NOT NULL AND pm.syncedSummaryID IS NOT ps.id)
                       OR (pm.syncedSummaryID = ps.id AND pm.summary IS NOT ps.summary))
                ORDER BY ps.visitedAt DESC LIMIT ?
                """, arguments: [deviceID, cutoff, deviceID, limit])
        }
    }
}
