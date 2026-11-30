import CryptoKit
import Foundation
import GRDB

/// A short summary of a page read on the iPhone, synced so Ask on the Mac knows it too. The only piece of reading
/// that leaves a device: address, title, a 2–3 sentence summary and when it was read, all encrypted (only the
/// profile and device ids are plain). Never the page's text, vectors or space, never Incognito. Only iPhones write rows; the Mac copies them
/// into its page memory and deletes them when it expires or forgets them. Hard deletes only: `deletedAt` stays nil.
public struct PageSummary: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "pageSummary"

    public let id: String
    public var profileID: String
    /// The iPhone's `Device.id`.
    public var deviceID: String
    public var url: URL
    public var title: String
    public var summary: String
    public var visitedAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?

    /// Normalizes `url` (fragment stripped) and clips `title` and `summary` to the synced limits.
    public init(profileID: String, deviceID: String, url: URL, title: String, summary: String,
                visitedAt: Date, modifiedAt: Date) {
        let url = BoazStore.normalizedPageURL(url)
        self.id = Self.identifier(profileID: profileID, url: url)
        self.profileID = profileID; self.deviceID = deviceID; self.url = url
        self.title = String(title.prefix(PageSummaryPolicy.maxTitle))
        self.summary = String(summary.prefix(PageSummaryPolicy.maxSummary))
        self.visitedAt = visitedAt; self.modifiedAt = modifiedAt; self.deletedAt = nil
    }

    /// "PageSummary", then `profileID` and the url, each prefixed by its UTF-8 byte count, hashed (as `SpaceRoute`):
    /// the record name never shows the address, and one page read on two iPhones is one record.
    static func identifier(profileID: String, url: URL) -> String {
        var bytes = Data("PageSummary".utf8)
        for field in [profileID, url.absoluteString] {
            let encoded = Data(field.utf8)
            withUnsafeBytes(of: UInt64(encoded.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(encoded)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

public enum PageSummaryPolicy {
    public static let retentionDays = 90
    public static let maxPerProfile = 10_000
    public static let maxSummary = 600
    public static let maxTitle = 300
    /// A page read again is summarized again at most once a day.
    public static let rewriteAfter: TimeInterval = 24 * 3600
    /// How long an iPhone page stays settled and in view before it is summarized.
    public static let dwell: TimeInterval = 8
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
    /// Upserts this page's summary (iPhone). Throws for Incognito. Writes nothing for the same summary within
    /// `rewriteAfter` of the last write, so a page read again doesn't sync again.
    public func recordPageSummary(profileID: String, deviceID: String, url: URL, title: String, summary: String,
                                  at date: Date = .now) async throws {
        guard profileID != PageMemoryPolicy.privateProfileID else { throw PageMemoryError.privateProfile }
        let value = PageSummary(profileID: profileID, deviceID: deviceID, url: url, title: title, summary: summary,
                                visitedAt: date, modifiedAt: date)
        try await writer.write { db in
            if let existing = try PageSummary.fetchOne(db, key: value.id), existing.summary == value.summary,
               date.timeIntervalSince(existing.modifiedAt) < PageSummaryPolicy.rewriteAfter { return }
            try value.save(db)
        }
    }

    /// When this page's summary was last written, so a recent one isn't made again.
    public func pageSummaryWrittenAt(profileID: String, url: URL) async throws -> Date? {
        let id = PageSummary.identifier(profileID: profileID, url: Self.normalizedPageURL(url))
        return try await writer.read { db in try PageSummary.fetchOne(db, key: id)?.modifiedAt }
    }

    /// Retention: deletes summaries read before `cutoff`, those of deleted profiles, and the oldest beyond the cap.
    /// Ordinary deletes, so they leave iCloud and every device too. A summary whose profile hasn't reached this
    /// device yet stays: the expiry and the cap bound it.
    @discardableResult
    public func purgePageSummaries(before cutoff: Date) async throws -> Int {
        try await writer.write { db in
            var deleted = try PageSummary.filter(Column("visitedAt") < cutoff).deleteAll(db)
            try db.execute(sql: """
                DELETE FROM pageSummary WHERE profileID IN (SELECT id FROM profile WHERE deletedAt IS NOT NULL)
                """)
            deleted += db.changesCount
            for profileID in try String.fetchAll(db, sql: "SELECT DISTINCT profileID FROM pageSummary") {
                let excess = try PageSummary.filter(Column("profileID") == profileID).fetchCount(db)
                    - PageSummaryPolicy.maxPerProfile
                guard excess > 0 else { continue }
                let oldest = try String.fetchAll(db, sql: """
                    SELECT id FROM pageSummary WHERE profileID = ? ORDER BY visitedAt ASC LIMIT ?
                    """, arguments: [profileID, excess])
                deleted += try PageSummary.deleteAll(db, keys: oldest)
            }
            return deleted
        }
    }

    /// Deletes the summaries read on `deviceID` (every summary when nil), everywhere, then VACUUM and checkpoints
    /// the WAL, so their text doesn't linger in free pages or in `boaz.sqlite-wal`. On the Mac, prefer
    /// `PageMemoryRetrieval.forgetSyncedSummaries()`, which also clears its vector cache.
    public func forgetPageSummaries(deviceID: String?) async throws {
        _ = try await writer.write { db in
            try (deviceID.map { PageSummary.filter(Column("deviceID") == $0) } ?? PageSummary.all()).deleteAll(db)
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

    /// Summaries the Mac's page memory doesn't reflect yet: no row for the page, a row last visited before the
    /// summary's visit, or a copy holding an older summary. Newest first. Only those of live profiles: one whose
    /// profile hasn't arrived yet waits without holding back newer ones.
    func pageSummariesToProject(limit: Int) async throws -> [PageSummary] {
        try await writer.read { db in
            try PageSummary.fetchAll(db, sql: """
                SELECT ps.* FROM pageSummary ps
                JOIN profile p ON p.id = ps.profileID AND p.deletedAt IS NULL
                LEFT JOIN pageMemory pm ON pm.profileID = ps.profileID AND pm.url = ps.url
                WHERE pm.id IS NULL OR pm.lastVisitedAt < ps.visitedAt
                   OR (pm.syncedSummaryID = ps.id AND pm.summary IS NOT ps.summary)
                ORDER BY ps.visitedAt DESC LIMIT ?
                """, arguments: [limit])
        }
    }
}
