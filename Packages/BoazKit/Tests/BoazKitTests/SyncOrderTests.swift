import CloudKit
import Foundation
import GRDB
import Testing
@testable import BoazKit

/// Two devices and iCloud, in memory, through the store's own sync functions. Each test deletes a space on one device
/// while the other still uses it, in one exact order.
@Suite("Sync, a space deleted elsewhere")
struct SyncOrderTests {
    /// iCloud: the newest copy of every record, and a log to fetch from.
    final class Cloud {
        var records: [CKRecord.ID: CKRecord] = [:]
        var log: [(id: CKRecord.ID, isDeleted: Bool)] = []
    }

    final class Device {
        let store: BoazStore
        private var cursor = 0

        init() throws { store = try BoazStore.inMemory() }

        /// One pass, as `CloudKitSync.syncPass`: fetch and merge, then send what is queued.
        func sync(_ cloud: Cloud) async throws {
            let changed = Array(Set(cloud.log[cursor...].map(\.id)))
            cursor = cloud.log.count
            try await store.applyServerChanges(
                modified: changed.compactMap { cloud.records[$0]?.copy() as? CKRecord },
                deleted: changed.filter { cloud.records[$0] == nil })
            for change in try store.pendingSyncChanges() {
                let id = try #require(change.cloudRecordID)
                if change.isDeletion {
                    cloud.records[id] = nil
                    try await store.didDelete(recordIDs: [id])
                } else if let record = try store.cloudRecord(for: id) {
                    cloud.records[id] = record.copy() as? CKRecord
                    _ = try await store.didSave(serverRecords: [record])
                }
                cloud.log.append((id, change.isDeletion))
                if cursor == cloud.log.count - 1 { cursor += 1 }
            }
        }

        func shows(_ tabID: String) throws -> Bool {
            let sidebar = try store.sidebar()
            for space in sidebar.spaces {
                for kind in [SidebarItem.ContainerKind.pinned, .unpinned] {
                    guard let box = sidebar.container(kind, in: space.id) else { continue }
                    if sidebar.descendants(of: box.id).contains(where: { $0.id == tabID }) { return true }
                }
            }
            return false
        }

        func tab(_ id: String, in space: Space, at date: Date) throws {
            let sidebar = try store.sidebar()
            let box = try #require(sidebar.container(.pinned, in: space.id))
            try store.save([SidebarItem(id: id, spaceID: space.id, profileID: space.profileID, parentID: box.id, kind: .tab,
                                        title: id, url: URL(string: "https://example.com/\(id)")!,
                                        position: sidebar.nextPosition(in: box.id), createdAt: date, modifiedAt: date)])
        }
    }

    private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    /// A library with the spaces Home and Work on both devices.
    private func pair() async throws -> (Device, Device, Cloud, home: Space, work: Space) {
        let (a, b, cloud) = (try Device(), try Device(), Cloud())
        try a.store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        let home = try a.store.createSpace(title: "Home", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        let work = try a.store.createSpace(title: "Work", icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        try await a.sync(cloud)
        try await b.sync(cloud)
        return (a, b, cloud, home, work)
    }

    private func settle(_ a: Device, _ b: Device, _ cloud: Cloud) async throws {
        for _ in 0..<3 { try await a.sync(cloud); try await b.sync(cloud) }
    }

    @Test func aTabPinnedToASpaceDeletedElsewhereIsNotLost() async throws {
        let (phone, mac, cloud, _, work) = try await pair()
        try mac.store.deleteSpace(work.id, at: at(10))
        try await mac.sync(cloud)
        // The share extension still lists Work: the phone hasn't synced since.
        try phone.tab("recipe", in: work, at: at(20))
        try await settle(phone, mac, cloud)
        for device in [phone, mac] {
            let archived = try device.store.archivedItems().contains { $0.title == "recipe" }
            #expect(try device.shows("recipe") || archived, "Live, in no space that shows, and not in the Archive")
        }
    }

    @Test func aSpaceRenamedHereAndDeletedThereStillWorks() async throws {
        let (a, b, cloud, _, work) = try await pair()
        try a.store.deleteSpace(work.id, at: at(10))
        try b.store.updateSpace(work.id, title: "Job", icon: nil, themeJSON: nil, at: at(20))
        try await settle(a, b, cloud)
        let sidebar = try a.store.sidebar()
        for space in sidebar.spaces {
            #expect(sidebar.container(.unpinned, in: space.id) != nil, "\(space.title) shows but can't hold a tab")
        }
    }

    @Test func twoDevicesNeverDeleteTheLastSpaceTogether() async throws {
        let (a, b, cloud, home, work) = try await pair()
        try a.store.deleteSpace(home.id, at: at(10))
        try b.store.deleteSpace(work.id, at: at(11))
        try await settle(a, b, cloud)
        #expect(try !a.store.sidebar().spaces.isEmpty)
    }
}
