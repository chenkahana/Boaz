import CryptoKit
import Foundation
import GRDB

/// A short summary of a page read on the iPhone, synced so Ask on the Mac knows it too. The only piece of reading
/// that leaves a device: address, title, a 2–3 sentence summary and when it was read (url, title and summary
/// encrypted). Never the page's text, vectors or space, never Incognito. Only iPhones write rows; the Mac copies them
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
