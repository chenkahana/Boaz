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

        /// One pass, as `CloudKitSync.syncPass`: fetch and merge, repair, then send what is queued.
        func sync(_ cloud: Cloud, repairing: Bool = true) async throws {
            let changed = Array(Set(cloud.log[cursor...].map(\.id)))
            cursor = cloud.log.count
            try await store.applyServerChanges(
                modified: changed.compactMap { cloud.records[$0]?.copy() as? CKRecord },
                deleted: changed.filter { cloud.records[$0] == nil })
            if repairing { try await store.repairSpaces() }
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

    @Test func aTabBothDevicesArchiveIsListedOnce() async throws {
        let (phone, mac, cloud, _, work) = try await pair()
        try mac.store.deleteSpace(work.id, at: at(10))
        try phone.tab("recipe", in: work, at: at(20))
        for device in [mac, phone, mac] { try await device.sync(cloud, repairing: false) }
        try await phone.store.repairSpaces(at: at(30))
        try await mac.store.repairSpaces(at: at(40))
        try await settle(phone, mac, cloud)
        for device in [phone, mac] {
            #expect(try device.store.archivedItems().map(\.title) == ["recipe"])
        }
    }

    @Test func aProfileComesBackWithItsRenamedSpace() async throws {
        let (a, b, cloud, _, _) = try await pair()
        try a.store.save([Profile(id: "p2", name: "Client", isDefault: false, modifiedAt: t0)])
        try a.store.save([SidebarItem(id: "p2-favorites", spaceID: nil, profileID: "p2", parentID: nil, kind: .container,
                                      containerKind: .favorites, position: 0, createdAt: t0, modifiedAt: t0)])
        let client = try a.store.createSpace(title: "Client", icon: nil, palette: .defaultPalette, profileID: "p2", at: t0)
        try await settle(a, b, cloud)
        try a.store.deleteSpace(client.id, at: at(10))
        try b.store.updateSpace(client.id, title: "Old client", icon: nil, themeJSON: nil, at: at(20))
        try await settle(a, b, cloud)
        for device in [a, b] {
            let sidebar = try device.store.sidebar()
            #expect(sidebar.spaces.contains { $0.title == "Old client" })
            #expect(sidebar.profiles.contains { $0.id == "p2" })
            #expect(sidebar.favoritesContainer(profileID: "p2") != nil)
        }
    }

    @Test func aTabThatArrivedBeforeItsSectionIsLeftAlone() async throws {
        let device = try Device()
        try device.store.save([SidebarItem(id: "early", spaceID: "unknown", profileID: "p1", parentID: "unknown-pinned",
                                           kind: .tab, title: "early", url: URL(string: "https://example.com")!,
                                           position: 0, createdAt: t0, modifiedAt: t0)])
        try await device.store.repairSpaces()
        #expect(try device.store.sidebar().item("early") != nil)
        #expect(try device.store.archivedItems().isEmpty)
    }

    @Test func aHealthyLibraryQueuesNothing() async throws {
        let (a, _, cloud, _, work) = try await pair()
        try a.tab("doc", in: work, at: at(1))
        try await a.sync(cloud)
        try await a.store.repairSpaces()
        #expect(try a.store.pendingSyncChanges().isEmpty)
    }

    /// The same first order through the shared folder, which has a pass of its own.
    @Test func aTabPinnedToADeletedSpaceIsKeptByFolderSyncToo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = try Device(), mac = try Device()
        func pass(_ device: Device, _ name: String) throws {
            _ = try FolderSyncPass(store: device.store, root: root, device: name, presenter: nil).run()
        }
        try mac.store.save([Profile(id: "p1", name: "Personal", isDefault: true, modifiedAt: t0)])
        for title in ["Home", "Work"] {
            try mac.store.createSpace(title: title, icon: nil, palette: .defaultPalette, profileID: "p1", at: t0)
        }
        try pass(mac, "mac")
        try pass(phone, "phone")
        let work = try #require(try phone.store.sidebar().spaces.first { $0.title == "Work" })
        try mac.store.deleteSpace(work.id, at: at(10))
        try pass(mac, "mac")
        try phone.tab("recipe", in: work, at: at(20))
        try pass(phone, "phone")
        try pass(mac, "mac")
        for device in [phone, mac] {
            #expect(try device.store.archivedItems().map(\.title) == ["recipe"])
        }
    }
}
