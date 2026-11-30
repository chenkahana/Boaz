import CloudKit
import CryptoKit
import Foundation
import GRDB

/// The synced tables. History, page memory and incognito tabs never reach CloudKit; the one piece of reading that
/// does is `PageSummary` (an iPhone page's summary, for Ask on the Mac). A build that predates a type skips its records.
public enum SyncRecordType: String, CaseIterable, Sendable {
    case profile = "Profile"
    case space = "Space"
    case sidebarItem = "SidebarItem"
    case archiveItem = "ArchiveItem"
    case device = "Device"
    case siteEngineRule = "SiteEngineRule"
    case spaceRoute = "SpaceRoute"
    case pageSummary = "PageSummary"

    var tableName: String {
        switch self {
        case .profile: Profile.databaseTableName
        case .space: Space.databaseTableName
        case .sidebarItem: SidebarItem.databaseTableName
        case .archiveItem: ArchiveItem.databaseTableName
        case .device: Device.databaseTableName
        case .siteEngineRule: SiteEngineRuleRecord.databaseTableName
        case .spaceRoute: SpaceRoute.databaseTableName
        case .pageSummary: PageSummary.databaseTableName
        }
    }

    var recordType: any SyncableRecord.Type {
        switch self {
        case .profile: Profile.self
        case .space: Space.self
        case .sidebarItem: SidebarItem.self
        case .archiveItem: ArchiveItem.self
        case .device: Device.self
        case .siteEngineRule: SiteEngineRuleRecord.self
        case .spaceRoute: SpaceRoute.self
        case .pageSummary: PageSummary.self
        }
    }

    /// Whether the folder transport carries this type. The folder holds plain JSON anyone with access can read, so
    /// page summaries (encrypted on CloudKit) never go there; they wait in the queue for iCloud.
    var travelsByFolder: Bool { self != .pageSummary }
}

/// A store record that maps onto one `CKRecord`.
public protocol SyncableRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static var syncType: SyncRecordType { get }
    /// Fields that only make sense together (a move is parent + position) and merge as one unit.
    static var mergeGroups: [[String]] { get }
    var id: String { get }
    var modifiedAt: Date { get set }
    var deletedAt: Date? { get set }
    /// Writes every field into `record`. URLs and titles go into `encryptedValues`.
    func write(to record: CKRecord)
    init(cloudRecord record: CKRecord) throws
    /// Copies fields that belong to this device only (never synced) from the local row onto an incoming copy.
    mutating func keepDeviceLocalFields(from local: Self)
    /// The record's web addresses, checked on records from other devices.
    var webAddresses: [URL] { get }
}

extension SyncableRecord {
    public static var mergeGroups: [[String]] { [] }
    public mutating func keepDeviceLocalFields(from local: Self) {}

    /// Whether the row reads back once stored. Dates are stored as text for years 1–9999 only; a row outside that
    /// can't be decoded, which breaks every read of its table. Checked on records from other devices.
    var survivesStorage: Bool { (try? Self(row: Row(databaseDictionary))) != nil }

    /// Whether every address in the record is a web address. Records come from other devices or from anyone who can
    /// write to a sync folder, so a `javascript:` or `file:` address is refused, as the importers refuse it.
    var hasOnlyWebAddresses: Bool {
        webAddresses.allSatisfy { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    public var webAddresses: [URL] { [] }
}

public enum SyncMappingError: Error, Equatable {
    case wrongRecordType(String)
    case badRecordName(String)
    case missingField(String)
}

/// Pure CKRecord <-> store record conversions.
public enum SyncMapping {
    public static let zoneName = "Boaz"
    public static var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName) }

    /// Record names are "<Type>:<id>" so a pending change identifies its table.
    public static func recordID(_ type: SyncRecordType, _ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(type.rawValue):\(id)", zoneID: zoneID)
    }

    public static func parse(_ recordID: CKRecord.ID) -> (type: SyncRecordType, id: String)? {
        let name = recordID.recordName
        guard let colon = name.firstIndex(of: ":"),
              let type = SyncRecordType(rawValue: String(name[..<colon])) else { return nil }
        return (type, String(name[name.index(after: colon)...]))
    }

    /// Builds the record to upload. `systemFields` (from a previous server round trip) carries the change tag.
    public static func record<R: SyncableRecord>(for value: R, systemFields: Data? = nil) -> CKRecord {
        let id = recordID(R.syncType, value.id)
        let record = systemFields.flatMap(decodeSystemFields).flatMap { $0.recordID == id ? $0 : nil }
            ?? CKRecord(recordType: R.syncType.rawValue, recordID: id)
        value.write(to: record)
        return record
    }

    public static func value<R: SyncableRecord>(_ type: R.Type, from record: CKRecord) throws -> R {
        try R(cloudRecord: record)
    }

    public static func encodeSystemFields(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    public static func decodeSystemFields(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    // MARK: Field helpers

    static func check<R: SyncableRecord>(_ record: CKRecord, is type: R.Type) throws -> String {
        guard record.recordType == R.syncType.rawValue else { throw SyncMappingError.wrongRecordType(record.recordType) }
        guard let parsed = parse(record.recordID), parsed.type == R.syncType else {
            throw SyncMappingError.badRecordName(record.recordID.recordName)
        }
        return parsed.id
    }
}

extension JSONEncoder {
    /// Keys in order, so equal values encode to equal text.
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}

extension CKRecord {
    func required<T>(_ key: String, _ value: T?) throws -> T {
        guard let value else { throw SyncMappingError.missingField(key) }
        return value
    }
    func string(_ key: String) -> String? { self[key] as? String }
    func date(_ key: String) -> Date? { self[key] as? Date }
    /// Finite values only: SQLite stores NaN as NULL, which a NOT NULL column rejects.
    func double(_ key: String) -> Double? { (self[key] as? NSNumber).map(\.doubleValue).flatMap { $0.isFinite ? $0 : nil } }
    func bool(_ key: String) -> Bool? { (self[key] as? NSNumber)?.boolValue }
    func secretString(_ key: String) -> String? { encryptedValues[key] as? String }
    func secretData(_ key: String) -> Data? { encryptedValues[key] as? Data }
    func secretDate(_ key: String) -> Date? { encryptedValues[key] as? Date }
}

// MARK: - Conformances

extension Profile: SyncableRecord {
    public static var syncType: SyncRecordType { .profile }

    // `dataStoreID` names this device's WebKit store (its logins), so it is device-local and never synced.
    // Older records may still carry a "dataStoreID" field; it is ignored.
    public func write(to record: CKRecord) {
        record.encryptedValues["name"] = name
        record["isDefault"] = isDefault
        record["modifiedAt"] = modifiedAt
        record["deletedAt"] = deletedAt
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: Profile.self)
        self.init(id: id,
                  name: try r.required("name", r.secretString("name")),
                  dataStoreID: Self.dataStoreID(forNew: id),
                  isDefault: r.bool("isDefault") ?? false,
                  modifiedAt: try r.required("modifiedAt", r.date("modifiedAt")),
                  deletedAt: r.date("deletedAt"))
    }

    public mutating func keepDeviceLocalFields(from local: Profile) { dataStoreID = local.dataStoreID }

    /// The store id for a profile first seen from another device: derived from its id, so it is stable.
    static func dataStoreID(forNew id: String) -> UUID {
        Array(SHA256.hash(data: Data("Profile.dataStoreID:\(id)".utf8))).withUnsafeBufferPointer {
            NSUUID(uuidBytes: $0.baseAddress) as UUID
        }
    }
}

extension Space: SyncableRecord {
    public static var syncType: SyncRecordType { .space }
    public static var mergeGroups: [[String]] { [["profileID", "position"]] }

    public func write(to record: CKRecord) {
        record.encryptedValues["title"] = title
        record.encryptedValues["icon"] = icon
        // Arc `windowTheme` JSON, verbatim. Themes are a few KB, well under the 1 MB record limit.
        record.encryptedValues["themeJSON"] = themeJSON
        record["profileID"] = profileID
        record["position"] = position
        record["modifiedAt"] = modifiedAt
        record["deletedAt"] = deletedAt
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: Space.self)
        self.init(id: id,
                  title: r.secretString("title") ?? "",
                  icon: r.secretString("icon"),
                  themeJSON: r.secretData("themeJSON"),
                  profileID: try r.required("profileID", r.string("profileID")),
                  position: r.double("position") ?? 0,
                  modifiedAt: try r.required("modifiedAt", r.date("modifiedAt")),
                  deletedAt: r.date("deletedAt"))
    }
}

extension SidebarItem: SyncableRecord {
    public static var syncType: SyncRecordType { .sidebarItem }
    public static var mergeGroups: [[String]] { [["parentID", "spaceID", "profileID", "position", "deviceID"]] }

    public func write(to record: CKRecord) {
        record["spaceID"] = spaceID
        record["profileID"] = profileID
        record["parentID"] = parentID
        record["kind"] = kind.rawValue
        record["containerKind"] = containerKind?.rawValue
        record.encryptedValues["title"] = title
        record.encryptedValues["url"] = url?.absoluteString
        record["isUnread"] = isUnread
        record["isExpanded"] = isExpanded
        record["position"] = position
        record["createdAt"] = createdAt
        record["lastActiveAt"] = lastActiveAt
        record["modifiedAt"] = modifiedAt
        record["deletedAt"] = deletedAt
        record["deviceID"] = deviceID
        record.encryptedValues["liveSource"] = liveSource.flatMap { try? JSONEncoder.sorted.encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) }
        record.encryptedValues["icon"] = icon
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: SidebarItem.self)
        self.init(id: id,
                  spaceID: r.string("spaceID"),
                  profileID: try r.required("profileID", r.string("profileID")),
                  parentID: r.string("parentID"),
                  kind: try r.required("kind", r.string("kind").flatMap(Kind.init(rawValue:))),
                  containerKind: r.string("containerKind").flatMap(ContainerKind.init(rawValue:)),
                  title: r.secretString("title"),
                  url: r.secretString("url").flatMap(URL.init(string:)),
                  isUnread: r.bool("isUnread") ?? false,
                  isExpanded: r.bool("isExpanded") ?? true,
                  position: r.double("position") ?? 0,
                  createdAt: r.date("createdAt") ?? r.creationDate ?? .now,
                  lastActiveAt: r.date("lastActiveAt"),
                  modifiedAt: try r.required("modifiedAt", r.date("modifiedAt")),
                  deletedAt: r.date("deletedAt"),
                  // Absent on records from before devices were recorded: those show on every device.
                  deviceID: r.string("deviceID"),
                  liveSource: r.secretString("liveSource").flatMap { try? JSONDecoder().decode(LiveSource.self, from: Data($0.utf8)) },
                  icon: r.secretString("icon"))
    }

    public var webAddresses: [URL] { url.map { [$0] } ?? [] }
}

extension ArchiveItem: SyncableRecord {
    public static var syncType: SyncRecordType { .archiveItem }

    public func write(to record: CKRecord) {
        record["profileID"] = profileID
        record["spaceID"] = spaceID
        record.encryptedValues["title"] = title
        record.encryptedValues["url"] = url.absoluteString
        record["archivedAt"] = archivedAt
        record["reason"] = reason
        record["modifiedAt"] = modifiedAt
        record["deletedAt"] = deletedAt
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: ArchiveItem.self)
        self.init(id: id,
                  profileID: try r.required("profileID", r.string("profileID")),
                  spaceID: r.string("spaceID"),
                  title: r.secretString("title"),
                  url: try r.required("url", r.secretString("url").flatMap(URL.init(string:))),
                  archivedAt: try r.required("archivedAt", r.date("archivedAt")),
                  reason: r.string("reason") ?? "closed",
                  modifiedAt: try r.required("modifiedAt", r.date("modifiedAt")),
                  deletedAt: r.date("deletedAt"))
    }

    public var webAddresses: [URL] { [url] }
}

extension Device: SyncableRecord {
    public static var syncType: SyncRecordType { .device }

    public func write(to record: CKRecord) {
        record.encryptedValues["name"] = name
        record["platform"] = platform.rawValue
        record["lastSeenAt"] = lastSeenAt
        record["modifiedAt"] = modifiedAt
        record["deletedAt"] = deletedAt
    }

    public init(cloudRecord r: CKRecord) throws {
        let id = try SyncMapping.check(r, is: Device.self)
        self.init(id: id,
                  name: r.secretString("name") ?? "",
                  platform: try r.required("platform", r.string("platform").flatMap(Platform.init(rawValue:))),
                  lastSeenAt: r.date("lastSeenAt") ?? .distantPast,
                  modifiedAt: try r.required("modifiedAt", r.date("modifiedAt")),
                  deletedAt: r.date("deletedAt"))
    }
}
