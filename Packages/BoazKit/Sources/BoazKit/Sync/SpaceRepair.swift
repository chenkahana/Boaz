import Foundation
import GRDB

extension BoazStore {
    /// Puts right what merging record by record can't see: a space deleted on one device while another still used it.
    ///
    /// - With every space deleted (two devices each removed one of the last two), the one deleted last comes back.
    /// - A live space whose sections or profile went with its deletion (an edit made later brought only the space
    ///   back) gets them back.
    /// - Tabs added to a space after it was deleted elsewhere go to the Archive, as `deleteSpace` sends the others.
    ///
    /// Call it only once a fetch has brought everything: halfway through one, what looks missing may be on its way.
    /// It acts on deleted records only, never on absent ones, and these are local, synced edits. Two devices that
    /// repair the same library make the same choices, so they don't end up with two copies.
    /// Runs on the database's queue.
    public func repairSpaces(at date: Date = .now) async throws {
        try await writer.write { db in try Self.repairSpaces(at: date, in: db) }
    }

    static func repairSpaces(at date: Date, in db: Database) throws {
        let live = Column("deletedAt") == nil
        let lastDeleted = [Column("deletedAt").desc, Column("id").asc]

        if try Space.filter(live).fetchCount(db) == 0,
           var space = try Space.order(lastDeleted).fetchOne(db) {
            try restore(&space, at: date, in: db)
        }

        for space in try Space.filter(live).fetchAll(db) {
            if var profile = try Profile.fetchOne(db, key: space.profileID), profile.deletedAt != nil {
                try restore(&profile, at: date, in: db)
            }
            for kind in [SidebarItem.ContainerKind.pinned, .unpinned, .favorites] {
                // Favorites belong to the profile, not to one of its spaces.
                let owner: SQLExpression = kind == .favorites
                    ? Column("spaceID") == nil && Column("profileID") == space.profileID
                    : Column("spaceID") == space.id
                let sections = SidebarItem.filter(owner && Column("kind") == SidebarItem.Kind.container.rawValue
                                                  && Column("containerKind") == kind.rawValue)
                if try sections.filter(live).fetchCount(db) == 0,
                   var section = try sections.order(lastDeleted).fetchOne(db) {
                    try restore(&section, at: date, in: db)
                }
            }
        }

        let stranded = try SidebarItem.fetchAll(db, sql: """
            WITH RECURSIVE inside(id) AS (
                SELECT sidebarItem.id FROM sidebarItem JOIN space ON space.id = sidebarItem.spaceID
                WHERE sidebarItem.kind = 'container' AND space.deletedAt IS NOT NULL
                UNION
                SELECT sidebarItem.id FROM sidebarItem JOIN inside ON sidebarItem.parentID = inside.id
            )
            SELECT * FROM sidebarItem WHERE deletedAt IS NULL AND id IN (SELECT id FROM inside)
            """)
        for var item in stranded {
            if item.kind == .tab {
                try Self.archive(item, reason: "spaceDeleted", entryID: "stranded-\(item.id)", at: date, in: db)
            } else {
                item.deletedAt = date
                item.modifiedAt = date
                try item.update(db)
            }
        }
    }

    private static func restore<R: SyncableRecord>(_ record: inout R, at date: Date, in db: Database) throws {
        record.deletedAt = nil
        record.modifiedAt = date
        try record.update(db)
    }
}
