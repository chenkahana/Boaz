import CryptoKit
import Foundation
import GRDB

/// One state of a page the user stayed on: a summary of what the page showed from `capturedAt`, still true at
/// `lastSeenAt`. A page whose content changes while it's viewed (a price, a score, a search's results) gets a new
/// row for each meaningful change, never an overwrite: the key is (profileID, url, capturedAt). The same content
/// seen again, then or on a later visit, only moves `lastSeenAt`. Holds the summary and a fingerprint of the text
/// (`PageMemoryStateFingerprint`), never the page's text or HTML. Local only: never synced, never for Incognito.
public struct PageMemoryState: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: String
    public var profileID: String
    public var spaceID: String?
    public var url: URL            // fragment stripped (URL.isSamePage semantics)
    public var host: String
    public var title: String
    /// 3-5 sentences keeping the details the page showed (names, prices, times, dates, numbers, places).
    public var summary: String
    /// `PageMemoryStateFingerprint.textHash` of the text the summary was made from.
    public var contentHash: String
    /// `PageMemoryStateFingerprint.factHash`.
    public var factHash: String
    /// `PageMemoryStateFingerprint.wordSignature`, as `signatureData`.
    public var wordSignature: Data
    public var language: String?   // NLLanguage raw value the vector was made for
    public var vector: Data?       // embedding of title + summary; nil when no embedding for its language
    /// Versioned local-only vector in a space shared across languages. Separate from the legacy language vector
    /// so retrieval can keep working while an optional model is absent or a migration is only partly complete.
    var semanticVersion: String?
    var semanticVector: Data?
    public var capturedAt: Date
    public var lastSeenAt: Date

    public static let databaseTableName = "pageMemoryState"

    public init(id: String = UUID().uuidString, profileID: String, spaceID: String?, url: URL, host: String,
                title: String, summary: String, fingerprint: PageMemoryStateFingerprint, language: String?,
                vector: Data?, capturedAt: Date, lastSeenAt: Date? = nil) {
        self.id = id; self.profileID = profileID; self.spaceID = spaceID; self.url = url; self.host = host
        self.title = title; self.summary = summary; self.contentHash = fingerprint.textHash
        self.factHash = fingerprint.factHash; self.wordSignature = fingerprint.signatureData
        self.language = language; self.vector = vector; self.capturedAt = capturedAt
        self.lastSeenAt = lastSeenAt ?? capturedAt
    }
}

public enum PageMemoryStatePolicy {
    /// In-view time (not wall time) a page needs before its states are kept.
    public static let activeThreshold: TimeInterval = 4
    /// In-view time between two re-reads of a page already kept, to catch content that changed on its own.
    public static let recheckInterval: TimeInterval = 15
    /// Oldest (by `lastSeenAt`) first beyond this, per profile.
    public static let maxStatesPerProfile = 50_000
    /// How many of the most recently seen states a search compares by meaning (about 10 MB of vectors), read per
    /// search rather than cached: a new state arrives every few seconds of browsing.
    public static let maxVectorsSearched = 5_000
}

/// What makes two reads of a page the same state, without keeping its text. `textHash` is the text with whitespace
/// collapsed and volatile noise dropped (times of day, "5 minutes ago", view and like counters): equal means
/// unchanged, the cheap check. Otherwise a change counts only when the page's numbers changed (`factHash`: a price,
/// a score, a date) or more than a few percent of its words did (`wordSignature`, a MinHash of its word set), so a
/// rotating headline or one reworded line on a long page isn't a new state.
public struct PageMemoryStateFingerprint: Sendable, Hashable {
    public static let slots = 128
    /// Estimated word-set Jaccard at or above which two reads are the same state: about 2% of words differing.
    public static let minSimilarity = 0.96

    public let textHash: String
    public let factHash: String
    public let wordSignature: [UInt32]

    public init(text: String) {
        let normalized = Self.normalized(text)
        textHash = Self.sha256(normalized)
        let tokens = normalized.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let facts = tokens.filter { $0.contains(where: \.isNumber) }.sorted()
        factHash = Self.sha256(facts.joined(separator: " "))
        wordSignature = Self.minHash(Set(tokens.filter { !$0.contains(where: \.isNumber) }))
    }

    init(textHash: String, factHash: String, wordSignature: [UInt32]) {
        self.textHash = textHash; self.factHash = factHash; self.wordSignature = wordSignature
    }

    init(of state: PageMemoryState) {
        self.init(textHash: state.contentHash, factHash: state.factHash,
                  wordSignature: Self.signature(from: state.wordSignature))
    }

    /// Whether this read shows what `other` showed, give or take noise and small edits.
    public func isSameState(as other: PageMemoryStateFingerprint) -> Bool {
        if textHash == other.textHash { return true }
        guard factHash == other.factHash else { return false }
        return similarity(to: other) >= Self.minSimilarity
    }

    /// The estimated Jaccard similarity of the two word sets.
    func similarity(to other: PageMemoryStateFingerprint) -> Double {
        guard wordSignature.count == other.wordSignature.count, !wordSignature.isEmpty else { return 0 }
        let equal = zip(wordSignature, other.wordSignature).filter { $0 == $1 }.count
        return Double(equal) / Double(wordSignature.count)
    }

    public var signatureData: Data { wordSignature.withUnsafeBufferPointer { Data(buffer: $0) } }

    static func signature(from data: Data) -> [UInt32] {
        data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// Lowercased, each line's whitespace collapsed, noise dropped, empty lines gone.
    static func normalized(_ text: String) -> String {
        text.lowercased().components(separatedBy: .newlines).compactMap { line -> String? in
            var line = line
            for noise in noise { line = line.replacing(noise, with: " ") }
            let words = line.split(whereSeparator: \.isWhitespace)
            return words.isEmpty ? nil : words.joined(separator: " ")
        }.joined(separator: "\n")
    }

    // MARK: Noise (immutable once built; `Regex` just isn't marked `Sendable`)

    nonisolated(unsafe) private static let noise: [Regex<Substring>] = [
        // "5 minutes ago", "an hour ago", "2h ago", "just now".
        #/(?:\b(?:\d+|an?|one)\s*(?:s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|d|days?|w|wks?|weeks?|mo|months?|y|yrs?|years?)\s+ago\b)|\bjust now\b/#,
        // A time of day: "14:05", "2:05:33 pm".
        #/\b\d{1,2}:\d{2}(?::\d{2})?(?:\s*[ap]\.?\s?m\b\.?)?/#,
        // Counters: "1,234 views", "12k likes", "3 people are viewing".
        #/\b\d[\d,.]*\s*[km]?\s+(?:views?|likes?|comments?|shares?|followers?|watching|viewers?|reactions?|replies|reply|retweets?|reposts?|upvotes?|people (?:are )?(?:viewing|watching|looking))\b/#,
    ]

    // MARK: Hashing

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// One minimum per slot over the words, each slot hashing every word with its own seed.
    private static func minHash(_ words: Set<String>) -> [UInt32] {
        var mins = [UInt32](repeating: .max, count: slots)
        for word in words {
            let base = fnv1a(word)
            for slot in 0..<slots {
                let hashed = UInt32(truncatingIfNeeded: splitMix(base ^ seeds[slot]) >> 32)
                if hashed < mins[slot] { mins[slot] = hashed }
            }
        }
        return mins
    }

    private static let seeds: [UInt64] = (0..<slots).map { splitMix(UInt64($0) &+ 0x9E37_79B9_7F4A_7C15) }

    private static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return hash
    }

    private static func splitMix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Counts the time a page is in view, from samples the app takes while it's open, and says when it's due a read:
/// first at `activeThreshold`, then every `recheckInterval` of further in-view time, or at the next sample after
/// `requestCheck` (a same-document navigation). Pure: the app passes the clock in.
public struct PageMemoryStateDwell: Sendable, Equatable {
    /// The most one gap between samples adds, so a stall or a sleep between two in-view samples counts as no more.
    public static let maxSampleGap: TimeInterval = 5

    public private(set) var activeTime: TimeInterval = 0
    private var lastInViewSample: Date?
    private var activeTimeAtLastCheck: TimeInterval?
    private var checkRequested = false

    public init() {}

    /// Time since the previous sample counts only when the page was in view at both.
    public mutating func sample(inView: Bool, at now: Date) {
        if inView, let last = lastInViewSample {
            activeTime += min(max(0, now.timeIntervalSince(last)), Self.maxSampleGap)
        }
        lastInViewSample = inView ? now : nil
    }

    public var reachedThreshold: Bool { activeTime >= PageMemoryStatePolicy.activeThreshold }

    public var isDue: Bool {
        guard reachedThreshold else { return false }
        guard let last = activeTimeAtLastCheck else { return true }
        return checkRequested || activeTime - last >= PageMemoryStatePolicy.recheckInterval
    }

    /// The page moved within its document (`pushState`): read it again at the next sample past the threshold.
    public mutating func requestCheck() { checkRequested = true }

    public mutating func didCheck() {
        activeTimeAtLastCheck = activeTime
        checkRequested = false
    }
}

extension BoazStore {
    // MARK: Page states

    /// When the page's latest state is the same as `fingerprint` (`isSameState`), moves its `lastSeenAt` to `date`
    /// and returns true: nothing to summarize. False when there's no state yet or the content changed.
    public func touchPageState(profileID: String, url: URL, fingerprint: PageMemoryStateFingerprint,
                               at date: Date = .now) async throws -> Bool {
        let url = Self.normalizedPageURL(url)
        return try await writer.write { db in
            try Self.touchLatestPageState(db, profileID: profileID, url: url, fingerprint: fingerprint, at: date)
        }
    }

    /// Appends a state, unless the page's latest state is the same (`isSameState`; then only its `lastSeenAt`
    /// moves) or one at the same moment exists. Never overwrites. Throws `PageMemoryError.privateProfile` for
    /// Incognito. Returns whether a row was added.
    @discardableResult
    public func appendPageState(_ state: PageMemoryState) async throws -> Bool {
        guard state.profileID != PageMemoryPolicy.privateProfileID else { throw PageMemoryError.privateProfile }
        var normalized = state
        normalized.url = Self.normalizedPageURL(state.url)
        let state = normalized
        return try await writer.write { db in
            guard try !Self.touchLatestPageState(db, profileID: state.profileID, url: state.url,
                                                 fingerprint: PageMemoryStateFingerprint(of: state),
                                                 at: state.lastSeenAt) else { return false }
            try state.insert(db, onConflict: .ignore)
            return db.changesCount > 0
        }
    }

    private static func touchLatestPageState(_ db: Database, profileID: String, url: URL,
                                             fingerprint: PageMemoryStateFingerprint, at date: Date) throws -> Bool {
        guard let latest = try PageMemoryState
            .filter(Column("profileID") == profileID && Column("url") == url.absoluteString)
            .order(Column("capturedAt").desc).fetchOne(db),
              PageMemoryStateFingerprint(of: latest).isSameState(as: fingerprint) else { return false }
        if date > latest.lastSeenAt {
            try db.execute(sql: "UPDATE pageMemoryState SET lastSeenAt = ? WHERE id = ?", arguments: [date, latest.id])
        }
        return true
    }

    /// LIKE prefilter: states whose title, url or summary contain any term, most recently seen first. `profileID`
    /// nil reads every profile but Incognito.
    public func pageStateCandidates(profileID: String?, terms: [String], limit: Int) async throws -> [PageMemoryState] {
        guard !terms.isEmpty else { return [] }
        return try await writer.read { db in
            var condition: any SQLSpecificExpressible = Column("id") == nil // always false, ORed below
            for term in terms {
                let pattern = Self.pageMemoryLikePattern(term)
                condition = condition || Column("title").like(pattern, escape: "\\")
                    || Column("url").like(pattern, escape: "\\")
                    || Column("summary").like(pattern, escape: "\\")
            }
            return try PageMemoryState.filter(Self.pageMemoryProfile(profileID)).filter(condition)
                .order(Column("lastSeenAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// The vectors of the `limit` states seen most recently: older ones are found by their words only. `profileID`
    /// nil reads every profile but Incognito.
    public func pageStateVectors(profileID: String?, language: String,
                                 limit: Int = PageMemoryStatePolicy.maxVectorsSearched) async throws
        -> [(id: String, vector: Data)] {
        try await writer.read { db in
            try Row.fetchAll(db, PageMemoryState.select(Column("id"), Column("vector"))
                .filter(Self.pageMemoryProfile(profileID))
                .filter(Column("language") == language && Column("vector") != nil)
                .order(Column("lastSeenAt").desc).limit(limit))
                .map { (id: $0["id"], vector: $0["vector"]) }
        }
    }

    /// States by id, limited to one profile (every profile but Incognito when nil): an id from another profile
    /// returns nothing.
    public func pageStates(ids: [String], profileID: String?) async throws -> [PageMemoryState] {
        guard !ids.isEmpty else { return [] }
        return try await writer.read { db in
            try PageMemoryState.filter(keys: ids).filter(Self.pageMemoryProfile(profileID)).fetchAll(db)
        }
    }

    /// The page's latest state, whose summary a new one says what changed from.
    public func latestPageState(profileID: String, url: URL) async throws -> PageMemoryState? {
        let url = Self.normalizedPageURL(url)
        return try await writer.read { db in
            try PageMemoryState.filter(Column("profileID") == profileID && Column("url") == url.absoluteString)
                .order(Column("capturedAt").desc).fetchOne(db)
        }
    }

    /// A page's states, newest first.
    public func pageStates(profileID: String, url: URL) async throws -> [PageMemoryState] {
        let url = Self.normalizedPageURL(url)
        return try await writer.read { db in
            try PageMemoryState.filter(Column("profileID") == profileID && Column("url") == url.absoluteString)
                .order(Column("capturedAt").desc).fetchAll(db)
        }
    }

    public func pageStateCount(profileID: String? = nil) async throws -> Int {
        try await writer.read { db in
            if let profileID {
                try PageMemoryState.filter(Column("profileID") == profileID).fetchCount(db)
            } else {
                try PageMemoryState.fetchCount(db)
            }
        }
    }

    /// Deletes the states whose page `matches` picks (a host just added to Never Remember), then checkpoints the WAL
    /// so their summaries don't linger in it. Callers should prefer `PageMemoryRetrieval.forgetStates(onHost:)`.
    func forgetPageStates(matching: @escaping @Sendable (URL) -> Bool) async throws {
        try await writer.write { db in
            let ids = try Row.fetchAll(db, sql: "SELECT id, url FROM pageMemoryState").compactMap { row -> String? in
                guard let url = URL(string: row["url"]), matching(url) else { return nil }
                return row["id"]
            }
            _ = try PageMemoryState.deleteAll(db, keys: ids)
        }
        try await writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    }

    /// Retention for states: drops those last seen before `cutoff`, those whose space or profile is gone, and the
    /// least recently seen beyond `maxPerProfile`.
    @discardableResult
    public func purgePageStates(before cutoff: Date,
                                maxPerProfile: Int = PageMemoryStatePolicy.maxStatesPerProfile) async throws -> Int {
        try await writer.write { db in
            var deleted = try PageMemoryState.filter(Column("lastSeenAt") < cutoff).deleteAll(db)
            try db.execute(sql: """
                DELETE FROM pageMemoryState WHERE spaceID IS NOT NULL
                AND spaceID NOT IN (SELECT id FROM space WHERE deletedAt IS NULL)
                """)
            deleted += db.changesCount
            try db.execute(sql: """
                DELETE FROM pageMemoryState WHERE profileID NOT IN (SELECT id FROM profile WHERE deletedAt IS NULL)
                """)
            deleted += db.changesCount
            for profileID in try String.fetchAll(db, sql: "SELECT DISTINCT profileID FROM pageMemoryState") {
                let excess = try PageMemoryState.filter(Column("profileID") == profileID).fetchCount(db) - maxPerProfile
                guard excess > 0 else { continue }
                try db.execute(sql: """
                    DELETE FROM pageMemoryState WHERE id IN (
                        SELECT id FROM pageMemoryState WHERE profileID = ? ORDER BY lastSeenAt ASC LIMIT ?)
                    """, arguments: [profileID, excess])
                deleted += db.changesCount
            }
            return deleted
        }
    }
}
