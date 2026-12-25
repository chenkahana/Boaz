import Foundation

/// Sidebar changes shown but not yet seen in a copy of the library. A copy read before a change was saved would undo it
/// on screen (a new tab would vanish until the next copy), so the change goes back on top until a copy has it.
public struct UnsavedItems: Sendable {
    private var items: [String: SidebarItem] = [:]
    /// How long a change waits for a copy that lists its item. Past that, the item was deleted elsewhere.
    static let patience: TimeInterval = 10

    public init() {}

    public mutating func add(_ changed: [SidebarItem]) {
        for item in changed { items[item.id] = item }
    }

    /// Changes that couldn't be saved: the library's version stands.
    public mutating func drop(_ failed: [SidebarItem]) {
        for item in failed where items[item.id]?.modifiedAt == item.modifiedAt { items[item.id] = nil }
    }

    /// `copy` with the changes it doesn't have yet.
    public mutating func applied(to copy: Sidebar, now: Date = .now) -> Sidebar {
        guard !items.isEmpty else { return copy }
        let spaces = Set(copy.spaces.map(\.id))
        items = items.filter { id, change in
            if let saved = copy.item(id) { return !saved.modifiedAt.isAtLeast(change.modifiedAt) }
            if let space = change.spaceID, !spaces.contains(space) { return false }
            return now.timeIntervalSince(change.modifiedAt) < Self.patience
        }
        var result = copy
        result.upsert(Array(items.values))
        return result
    }
}

extension Date {
    /// The library keeps milliseconds, so a saved date can come back slightly earlier.
    func isAtLeast(_ other: Date) -> Bool { timeIntervalSince(other) > -0.001 }
}
