import Foundation

/// The tabs picked in a sidebar, as files are in Finder: ⌘-click adds or drops one, ⇧-click picks everything from the
/// last one clicked to this one. The open tab is part of every selection, so it starts one with the first ⌘ or ⇧-click.
public struct TabSelection: Equatable, Sendable {
    public private(set) var ids: Set<String> = []
    /// Where a ⇧-click's range starts.
    private var anchor: String?
    /// What the last ⇧-click added, which the next one from the same anchor replaces.
    private var range: Set<String> = []

    public init() {}

    /// ⌘-click.
    public mutating func toggle(_ id: String, open: String?) {
        begin(open)
        if ids.remove(id) == nil { ids.insert(id) }
        anchor = id
        range = []
    }

    /// ⇧-click. `order` is the sidebar's visible tabs, top to bottom.
    public mutating func extend(to id: String, in order: [String], open: String?) {
        begin(open)
        guard let end = order.firstIndex(of: id) else { return }
        // Nothing to start from (an empty window, or a tab in a folder closed since): this one is the start.
        guard let from = anchor, let start = order.firstIndex(of: from) else {
            ids.insert(id)
            anchor = id
            range = []
            return
        }
        let kept = ids.subtracting(range).union([from])
        range = Set(order[min(start, end)...max(start, end)]).subtracting(kept)
        ids = kept.union(range)
    }

    private mutating func begin(_ open: String?) {
        guard ids.isEmpty, let open else { return }
        ids = [open]
        anchor = open
    }
}
