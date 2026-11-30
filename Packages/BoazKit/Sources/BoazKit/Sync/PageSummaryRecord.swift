import CloudKit
import Foundation

/// `PageSummary` on CloudKit. Address, title, summary and both dates are encrypted; only the profile and device ids
/// are plain. The
/// record merges as one unit (the newer write wins), and one whose name doesn't belong to its profile and address,
/// that is Incognito's, or that is over the limits is refused.
extension PageSummary: SyncableRecord {
    public static var syncType: SyncRecordType { .pageSummary }
    public static var mergeGroups: [[String]] { [["profileID", "deviceID", "url", "title", "summary", "visitedAt"]] }

    public func write(to record: CKRecord) {
        record.encryptedValues["url"] = url.absoluteString
        record.encryptedValues["title"] = title
        record.encryptedValues["summary"] = summary
        record.encryptedValues["visitedAt"] = visitedAt
        record.encryptedValues["modifiedAt"] = modifiedAt
        record["profileID"] = profileID
        record["deviceID"] = deviceID
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: PageSummary.self)
        let profileID = try r.required("profileID", r.string("profileID"))
        let title = try r.required("title", r.secretString("title"))
        let summary = try r.required("summary", r.secretString("summary"))
        guard profileID != PageMemoryPolicy.privateProfileID, !profileID.isEmpty,
              title.count <= PageSummaryPolicy.maxTitle, summary.count <= PageSummaryPolicy.maxSummary
        else { throw SyncMappingError.badRecordName(r.recordID.recordName) }
        self.init(profileID: profileID,
                  deviceID: try r.required("deviceID", r.string("deviceID")),
                  url: try r.required("url", r.secretString("url").flatMap(URL.init(string:))),
                  title: title, summary: summary,
                  visitedAt: try r.required("visitedAt", r.secretDate("visitedAt")),
                  modifiedAt: try r.required("modifiedAt", r.secretDate("modifiedAt")))
        guard self.id == id else { throw SyncMappingError.badRecordName(r.recordID.recordName) }
    }

    public var webAddresses: [URL] { [url] }
}
