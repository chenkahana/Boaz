import CryptoKit
import Foundation
import GRDB

/// Text Boaz kept from a page the user read. Local only: never synced, never for private tabs. A row copied from an
/// iPhone's synced `PageSummary` holds only that summary and says where it came from (`sourceDeviceID`).
public struct PageMemory: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: String
    public var profileID: String
    public var spaceID: String?
    public var url: URL            // fragment stripped (URL.isSamePage semantics)
    public var host: String
    public var title: String
    public var text: String        // excerpt, ≤ PageMemoryPolicy.maxExcerpt chars
    public var contentHash: String // SHA-256 hex of text, skip re-embedding when unchanged
    public var language: String?   // NLLanguage raw value the vector was made for
    public var vector: Data?       // Float32 little-endian × dimension; nil when no embedding for language
    /// Versioned local-only vector in a space shared across languages. Separate from the legacy language vector
    /// so retrieval can keep working while an optional model is absent or a migration is only partly complete.
    var semanticVersion: String?
    var semanticVector: Data?
    /// 2-3 plain sentences, filled in the background after capture; nil until then. Re-made only when `contentHash`
    /// changes. Never synced (same as every other column here).
    public var summary: String?
    public var capturedAt: Date
    public var lastVisitedAt: Date
    /// The `PageSummary` this row was copied from; nil for a page read on this device. Deleting that summary deletes
    /// this row (`pageSummary_unproject`); this device reading the page itself makes it its own row again.
    public var syncedSummaryID: String?
    /// The device the page was read on (an iPhone's `Device.id`); nil when read here.
    public var sourceDeviceID: String?

    public static let databaseTableName = "pageMemory"

    public init(id: String, profileID: String, spaceID: String?, url: URL, host: String, title: String,
                text: String, contentHash: String, language: String?, vector: Data?, summary: String? = nil,
                capturedAt: Date, lastVisitedAt: Date, syncedSummaryID: String? = nil, sourceDeviceID: String? = nil) {
        self.id = id; self.profileID = profileID; self.spaceID = spaceID; self.url = url; self.host = host
        self.title = title; self.text = text; self.contentHash = contentHash; self.language = language
        self.vector = vector; self.summary = summary; self.capturedAt = capturedAt; self.lastVisitedAt = lastVisitedAt
        self.syncedSummaryID = syncedSummaryID; self.sourceDeviceID = sourceDeviceID
    }

    /// SHA-256 hex of `text`, used to skip re-embedding unchanged pages.
    static func contentHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public enum PageMemoryError: Error, Equatable, Sendable {
    case privateProfile
}

public enum PageMemoryPolicy {
    public static let enabledKey = "pageMemoryEnabled"        // default true
    public static let retentionDaysKey = "pageMemoryRetentionDays" // default 90; options 30/90/365
    public static let excludedHostsKey = "pageMemoryExcludedHosts"  // [String]
    public static let defaultEnabled = true
    public static let defaultRetentionDays = 90
    public static let maxExcerpt = 8_000
    public static let maxPagesPerProfile = 30_000
    public static let recaptureAfter: TimeInterval = 24 * 3600
    public static let privateProfileID = "incognito"

    /// The single capture gate. Pure: the app passes everything in.
    public static func shouldCapture(url: URL?, isPrivate: Bool, profileID: String,
                                     memoryEnabled: Bool, aiFeaturesShown: Bool,
                                     excludedHosts: Set<String>) -> Bool {
        guard memoryEnabled, aiFeaturesShown, !isPrivate, profileID != privateProfileID else { return false }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard url.user(percentEncoded: false) == nil, url.password(percentEncoded: false) == nil else { return false }
        guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
        for excluded in excludedHosts {
            guard let excludedHost = Self.normalizedExcludedHost(excluded) else { continue }
            if host == excludedHost || host.hasSuffix("." + excludedHost) { return false }
        }
        return true
    }

    /// Normalizes a "Never remember" entry so it compares equal to `url.host`, however it was typed: with a
    /// scheme (`https://bank.com/`), a trailing dot (`bank.com.`), a port (`bank.com:443`), or as Unicode (an IDN
    /// is parsed through `URL`, which gives its punycode/ASCII form, matching what a real page's host resolves to).
    static func normalizedExcludedHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var host = URL(string: candidate)?.host(percentEncoded: false)?.lowercased(), !host.isEmpty else {
            return trimmed.lowercased()
        }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }
}

/// A summary made without the model: title, then the start of the excerpt. Used for a page whose language the
/// on-device model doesn't summarize, or when summarizing it failed.
public enum PageMemoryExtractiveSummary {
    /// How much of the excerpt's start this keeps, before trimming to a clean boundary.
    public static let bodyLength = 300

    /// Title, then up to `bodyLength` characters of the excerpt, cut at the last sentence end in that window, else
    /// the last word boundary, so it never stops mid-word or mid-sentence. Works the same for RTL text: Swift
    /// strings cut on character (grapheme cluster) boundaries, never inside one.
    public static func make(title: String, excerpt: String) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmedBody(excerpt)
        guard !title.isEmpty else { return body }
        guard !body.isEmpty else { return title }
        return "\(title). \(body)"
    }

    /// How long a page state's extractive summary may get.
    public static let stateLength = 700

    /// For a page state: `make`, then the excerpt's other lines holding numbers (prices, times, dates, scores) in
    /// page order, up to `stateLength` characters, so the details a later question asks about survive without the
    /// model.
    public static func makeState(title: String, excerpt: String) -> String {
        var summary = make(title: title, excerpt: excerpt)
        for line in excerpt.components(separatedBy: .newlines) {
            let line = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard line.contains(where: \.isNumber), !summary.contains(line) else { continue }
            guard summary.count + line.count + 3 <= stateLength else { continue }
            summary += " · " + line
        }
        return summary
    }

    static func trimmedBody(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > bodyLength else { return text }
        let cut = text.index(text.startIndex, offsetBy: bodyLength)
        let window = text[text.startIndex..<cut]
        if let lastSentence = window.lastIndex(where: { ".!?".contains($0) }) {
            return String(text[text.startIndex...lastSentence])
        }
        if let lastSpace = window.lastIndex(of: " ") {
            return String(text[text.startIndex..<lastSpace])
        }
        return String(window)
    }
}

extension BoazStore {
    // MARK: Page memory

    /// Upsert by (profileID, url). Throws `PageMemoryError.privateProfile` for the incognito profile (belt and braces).
    public func rememberPage(_ page: PageMemory) async throws {
        guard page.profileID != PageMemoryPolicy.privateProfileID else { throw PageMemoryError.privateProfile }
        let normalizedURL = Self.normalizedPageURL(page.url)
        try await writer.write { db in
            var page = page
            page.url = normalizedURL
            if let existingID = try String.fetchOne(db, sql:
                "SELECT id FROM pageMemory WHERE profileID = ? AND url = ?",
                arguments: [page.profileID, normalizedURL.absoluteString]) {
                page.id = existingID
                try page.update(db)
            } else {
                try page.insert(db)
            }
        }
    }

    /// When this page was last captured, so a recent one is only touched, not re-read.
    public func pageMemoryCapturedAt(profileID: String, url: URL) async throws -> Date? {
        let url = Self.normalizedPageURL(url)
        return try await writer.read { db in
            // A copy of an iPhone's summary doesn't count: this device still reads the page itself.
            try Date.fetchOne(db, sql: """
                SELECT capturedAt FROM pageMemory WHERE profileID = ? AND url = ? AND syncedSummaryID IS NULL
                """, arguments: [profileID, url.absoluteString])
        }
    }

    /// Stores a background-made summary, but only while the row's content hasn't changed since it was requested
    /// (`contentHash` still matches): a no-op once the page was re-captured or forgotten in the meantime.
    public func setPageMemorySummary(profileID: String, url: URL, contentHash: String, summary: String) async throws {
        let url = Self.normalizedPageURL(url)
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE pageMemory SET summary = ? WHERE profileID = ? AND url = ? AND contentHash = ?
                """, arguments: [summary, profileID, url.absoluteString, contentHash])
        }
    }

    /// Bumps `lastVisitedAt` without touching the stored text or vector.
    public func touchPageMemory(profileID: String, url: URL, at date: Date = .now) {
        let url = Self.normalizedPageURL(url)
        writeInBackground { db in
            try db.execute(sql: "UPDATE pageMemory SET lastVisitedAt = ? WHERE profileID = ? AND url = ?",
                           arguments: [date, profileID, url.absoluteString])
        }
    }

    /// Refreshes capture metadata without re-embedding: for a page whose text hasn't changed since the last
    /// capture, updates `capturedAt` (so the 24 h recapture gate reflects this visit, not just the first one),
    /// `lastVisitedAt`, `spaceID` (a page moved to another space is retagged) and `title`. A copy of an iPhone
    /// summary becomes this device's own row: it read the page itself.
    public func refreshPageMemory(profileID: String, url: URL, spaceID: String?, title: String,
                                  at date: Date = .now) async throws {
        let url = Self.normalizedPageURL(url)
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE pageMemory SET capturedAt = ?, lastVisitedAt = ?, spaceID = ?,
                    semanticVersion = CASE WHEN title = ? THEN semanticVersion ELSE NULL END,
                    semanticVector = CASE WHEN title = ? THEN semanticVector ELSE NULL END,
                    title = ?, syncedSummaryID = NULL, sourceDeviceID = NULL
                WHERE profileID = ? AND url = ?
                """, arguments: [date, date, spaceID, title, title, title, profileID, url.absoluteString])
        }
    }

    /// LIKE prefilter: rows whose title/url/text contain any term, newest first. `profileID` nil reads every
    /// profile but Incognito.
    public func pageMemoryCandidates(profileID: String?, terms: [String], limit: Int) async throws -> [PageMemory] {
        guard !terms.isEmpty else { return [] }
        return try await writer.read { db in
            var condition: any SQLSpecificExpressible = Column("id") == nil // always false, ORed below
            for term in terms {
                let pattern = Self.pageMemoryLikePattern(term)
                condition = condition || Column("title").like(pattern, escape: "\\")
                    || Column("url").like(pattern, escape: "\\")
                    || Column("text").like(pattern, escape: "\\")
                    || Column("summary").like(pattern, escape: "\\")
            }
            return try PageMemory.filter(Self.pageMemoryProfile(profileID)).filter(condition)
                .order(Column("lastVisitedAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// `profileID` nil reads every profile but Incognito.
    public func pageMemoryVectors(profileID: String?, language: String) async throws -> [(id: String, vector: Data)] {
        try await writer.read { db in
            try Row.fetchAll(db, PageMemory.select(Column("id"), Column("vector"))
                .filter(Self.pageMemoryProfile(profileID))
                .filter(Column("language") == language && Column("vector") != nil))
                .map { (id: $0["id"], vector: $0["vector"]) }
        }
    }

    func semanticPageVectors(profileID: String?, version: String, states: Bool) async throws -> [(id: String, vector: Data)] {
        try await writer.read { db in
            let condition = Self.pageMemoryProfile(profileID) && Column("semanticVersion") == version
                && Column("semanticVector") != nil
            let rows: [Row]
            if states {
                rows = try Row.fetchAll(db, PageMemoryState.select(Column("id"), Column("semanticVector"))
                    .filter(condition).order(Column("lastSeenAt").desc).limit(PageMemoryStatePolicy.maxVectorsSearched))
            } else {
                rows = try Row.fetchAll(db, PageMemory.select(Column("id"), Column("semanticVector")).filter(condition))
            }
            return rows.map { (id: $0["id"], vector: $0["semanticVector"]) }
        }
    }

    public func pageMemory(ids: [String]) async throws -> [PageMemory] {
        guard !ids.isEmpty else { return [] }
        return try await writer.read { db in try PageMemory.fetchAll(db, keys: ids) }
    }

    /// `pageMemory(ids:)` limited to one profile (every profile but Incognito when nil): an id from another
    /// profile returns nothing.
    public func pageMemory(ids: [String], profileID: String?) async throws -> [PageMemory] {
        guard !ids.isEmpty else { return [] }
        return try await writer.read { db in
            try PageMemory.filter(keys: ids).filter(Self.pageMemoryProfile(profileID)).fetchAll(db)
        }
    }

    public func pageMemoryCount(profileID: String? = nil) async throws -> Int {
        try await writer.read { db in
            if let profileID {
                try PageMemory.filter(Column("profileID") == profileID).fetchCount(db)
            } else {
                try PageMemory.fetchCount(db)
            }
        }
    }

    /// Forgets the pages read in a space and their states, and, everywhere, this device's synced entries made from
    /// those states. Callers should prefer `PageMemoryRetrieval.forget(spaceID:)`,
    /// which also drops this space's rows from the actor's vector cache; calling this directly leaves that cache stale until the next full invalidation.
    public func forgetPageMemory(spaceID: String) async throws {
        _ = try await writer.write { db in
            let states = try PageMemoryState.filter(Column("spaceID") == spaceID).fetchAll(db)
            if let deviceID = try Self.localDeviceID(db) {
                let entries = states.map { PageSummary(of: $0, deviceID: deviceID, modifiedAt: .now).id }
                try PageSummary.filter(keys: entries).filter(Column("deviceID") == deviceID).deleteAll(db)
            }
            _ = try PageMemoryState.deleteAll(db, keys: states.map(\.id))
            try PageMemory.filter(Column("spaceID") == spaceID).deleteAll(db)
        }
        // Truncate the WAL so deleted page text doesn't linger in `boaz.sqlite-wal` past this checkpoint.
        try await writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    }

    /// Deletes every row, every page state and every synced page summary (so pages read on the iPhone are forgotten everywhere), then
    /// VACUUM and checkpoints the WAL, so deleted text doesn't linger in free pages or in `boaz.sqlite-wal`. Callers
    /// should prefer `PageMemoryRetrieval.forgetAll()`, which also clears the actor's vector cache; calling this
    /// directly leaves that cache stale.
    public func forgetAllPageMemory() async throws {
        _ = try await writer.write { db in
            _ = try PageSummary.deleteAll(db)
            _ = try PageMemoryState.deleteAll(db)
            try PageMemory.deleteAll(db)
        }
        try await writer.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    /// Retention: drops rows with `lastVisitedAt` < cutoff, rows whose space is gone, rows whose profile was
    /// deleted, and this device's own oldest beyond the cap. Copies of other devices' pages never count toward the
    /// cap: they are bounded by their entries (each writer's cap and the expiry), and deleting one's entry here
    /// would make its device forget the page.
    @discardableResult
    public func purgePageMemory(before cutoff: Date) async throws -> Int {
        try await writer.write { db in
            var deleted = try PageMemory.filter(Column("lastVisitedAt") < cutoff).deleteAll(db)
            try db.execute(sql: """
                DELETE FROM pageMemory WHERE spaceID IS NOT NULL
                AND spaceID NOT IN (SELECT id FROM space WHERE deletedAt IS NULL)
                """)
            deleted += db.changesCount
            try db.execute(sql: """
                DELETE FROM pageMemory WHERE profileID NOT IN (SELECT id FROM profile WHERE deletedAt IS NULL)
                """)
            deleted += db.changesCount
            for profileID in try String.fetchAll(db, sql: "SELECT DISTINCT profileID FROM pageMemory") {
                let own = PageMemory.filter(Column("profileID") == profileID && Column("syncedSummaryID") == nil)
                let excess = try own.fetchCount(db) - PageMemoryPolicy.maxPagesPerProfile
                guard excess > 0 else { continue }
                let oldestIDs = try String.fetchAll(db, own.select(Column("id")).order(Column("lastVisitedAt"))
                    .limit(excess))
                deleted += try PageMemory.deleteAll(db, keys: oldestIDs)
            }
            return deleted
        }
    }

    // MARK: Internal helpers (shared with PageMemoryRetrieval)

    /// The full row for (profileID, url), fragment-normalized; with `profileID` nil, the most recently visited of
    /// any profile but Incognito. Internal: callers outside BoazKit use the ids/terms APIs above, which never need
    /// to look an exact URL up directly.
    func pageMemoryRow(profileID: String?, url: URL) async throws -> PageMemory? {
        let url = Self.normalizedPageURL(url)
        return try await writer.read { db in
            try PageMemory.filter(Self.pageMemoryProfile(profileID) && Column("url") == url.absoluteString)
                .order(Column("lastVisitedAt").desc).fetchOne(db)
        }
    }

    /// Rows of `profileID`, or of every profile but Incognito when nil.
    static func pageMemoryProfile(_ profileID: String?) -> SQLExpression {
        profileID.map { Column("profileID") == $0 } ?? (Column("profileID") != PageMemoryPolicy.privateProfileID)
    }

    /// Fragment stripped, as history treats "the same page" (`URL.isSamePage(as:)`).
    static func normalizedPageURL(_ url: URL) -> URL {
        guard url.fragment != nil else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url ?? url
    }

    /// A LIKE pattern for text containing `term`, with `%` and `_` matched as themselves.
    static func pageMemoryLikePattern(_ term: String) -> String {
        let escaped = term.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }
}
