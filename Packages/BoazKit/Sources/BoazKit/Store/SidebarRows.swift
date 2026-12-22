import Foundation

/// A sidebar list as a drag sees it: its visible rows, top to bottom, each one cell high. Works out where a dragged
/// row would land for a pointer over the list, so the list can open a gap there. Nothing here moves anything.
///
/// The gap passes a row once the pointer is past that row's middle. The row then moves up or down by a cell, so
/// the pointer has a whole cell to come back before they swap again: the rows never flicker at a boundary.
public struct SidebarRows: Equatable, Sendable {
    /// A place between rows: in `parent`, before `before`, or last.
    public struct Gap: Equatable, Sendable {
        public var parent: String
        public var before: String?

        public init(parent: String, before: String?) {
            self.parent = parent
            self.before = before
        }
    }

    /// What a drop would do: land in the gap, or in the folder `into` while the pointer is on one that shows no rows to
    /// open a gap between. The gap keeps its room meanwhile, so the folder doesn't move from under the pointer.
    public struct Aim: Equatable, Sendable {
        public var gap: Gap?
        public var into: String?

        public init(gap: Gap?, into: String? = nil) {
            self.gap = gap
            self.into = into
        }
    }

    /// `hint` is an empty group's "Drag tabs here".
    enum Kind { case tab, folder, hint }

    struct Row: Equatable {
        let id: String
        let parent: String
        let kind: Kind
        let depth: Int
    }

    let root: String
    private(set) var rows: [Row] = []
    /// The rows' items, top to bottom.
    public var ids: [String] { rows.filter { $0.kind != .hint }.map(\.id) }
    /// Where the row taken out by `lifting` was.
    public private(set) var home: Gap?

    /// `items` are the list's top rows, as shown. In Today (`groups`) folders are groups: an empty one shows a hint,
    /// and folders don't go in them.
    public init(_ items: [SidebarItem], in root: String, of sidebar: Sidebar, groups: Bool = false) {
        self.root = root
        func add(_ items: [SidebarItem], parent: String, depth: Int) {
            for item in items {
                rows.append(Row(id: item.id, parent: parent, kind: item.kind == .folder ? .folder : .tab, depth: depth))
                guard item.kind == .folder, item.isExpanded else { continue }
                let children = sidebar.children(of: item.id)
                add(children, parent: item.id, depth: depth + 1)
                if groups, children.isEmpty, item.liveSource == nil {
                    rows.append(Row(id: "\(item.id).hint", parent: item.id, kind: .hint, depth: depth + 1))
                }
            }
        }
        add(items, parent: root, depth: 0)
    }

    /// The list with `id`, and what shows under it, picked up.
    public func lifting(_ id: String) -> SidebarRows {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return self }
        let end = endOfRow(at: index)
        var lifted = self
        lifted.home = Gap(parent: rows[index].parent, before: rows[end...].first { $0.parent == rows[index].parent }?.id)
        lifted.rows.removeSubrange(index..<end)
        return lifted
    }

    /// Where a drop lands for a pointer `offset` cells below the first row's top. `current` is where it would have
    /// landed until now, as its gap is part of what's under the pointer. `nests` is false for a folder over Today,
    /// which lands between groups, never in one.
    public func aim(at offset: Double, from current: Aim? = nil, nests: Bool = true) -> Aim {
        guard offset < Double(rows.count + 1) else { return Aim(gap: Gap(parent: root, before: nil)) }
        let cell = max(0, Int(offset.rounded(.down)))
        let part = max(0, offset - Double(cell))
        let open = current?.gap.flatMap(index(of:))
        let fromAbove = open.map { $0 < cell } ?? false
        var target = cell
        if let row = row(inCell: cell, open: open) {
            let inside = rows.first { $0.parent == row.id }
            if nests, offset >= 0, row.kind == .hint || row.kind == .folder && inside?.kind ?? .hint == .hint {
                // A closed or empty folder takes the drop, but for the quarter on its far side, which lets the gap past
                // it. Nothing opens between an empty group and its hint.
                let holds = row.kind == .hint || (fromAbove ? part < 0.75 || inside != nil : part >= 0.25)
                if holds { return Aim(gap: current?.gap, into: row.kind == .hint ? row.parent : row.id) }
                target = cell
            } else if fromAbove {
                if part < 0.5 { target = cell - 1 }
            } else if part >= 0.5 {
                target = cell + 1
            }
        }
        var gaps = gaps(at: target, nests: nests)
        // Over the cell it came from it goes back, whatever part of the cell the pointer is on. But a
        // folder's last row coming back up from below lands right after the folder, until it's at the cell's top.
        if let home, index(of: home) == target {
            guard let place = gaps.firstIndex(of: home), place + 1 < gaps.count, let gap = current?.gap, gap != home,
                  let from = index(of: gap), from >= target, offset - Double(target) >= 0.25 else { return Aim(gap: home) }
            gaps.removeFirst(place + 1)
        }
        // Below a folder's last row, the cell's upper part is still the folder's and its lower part is after it.
        let depth = min(max(offset - Double(target), 0), 1) * Double(gaps.count)
        return Aim(gap: gaps[min(Int(depth), gaps.count - 1)])
    }

    /// How far to scroll each frame while something is held near the edge of the list, which runs from `top` to `bottom`.
    public static func scrollStep(at y: Double, top: Double, bottom: Double) -> Double {
        let edge = 28.0
        guard bottom - top > edge * 3, y >= top, y <= bottom else { return 0 }
        return y < top + edge ? -6 : y > bottom - edge ? 6 : 0
    }

    // MARK: Cells

    /// The row shown in `cell` with the gap open at `open`; nil on the gap and past the end.
    private func row(inCell cell: Int, open: Int?) -> Row? {
        guard cell != open else { return nil }
        let index = open.map { cell > $0 ? cell - 1 : cell } ?? cell
        return rows.indices.contains(index) ? rows[index] : nil
    }

    /// The cell a gap opens in; nil if its place is no longer in the list.
    func index(of gap: Gap) -> Int? {
        if let before = gap.before { return rows.firstIndex { $0.id == before } }
        if gap.parent == root { return rows.count }
        return rows.firstIndex { $0.id == gap.parent }.map(endOfRow(at:))
    }

    /// Past the row at `index` and everything showing under it.
    private func endOfRow(at index: Int) -> Int {
        rows[(index + 1)...].firstIndex { $0.depth <= rows[index].depth } ?? rows.count
    }

    /// The places a gap in `cell` can stand for, innermost first: under a folder's last row it's in that folder or
    /// after it.
    private func gaps(at cell: Int, nests: Bool) -> [Gap] {
        let next = cell < rows.count ? rows[cell] : nil
        guard cell > 0, var row = rows[..<min(cell, rows.count)].last else { return [Gap(parent: root, before: next?.id)] }
        var gaps: [Gap] = []
        if row.kind == .folder, let next, next.parent == row.id {
            gaps = [Gap(parent: row.id, before: next.id)]
        } else {
            if row.kind == .hint, let group = rows.first(where: { $0.id == row.parent }) { row = group }
            // An open folder whose only row is the one held.
            if home?.parent == row.id { gaps.append(Gap(parent: row.id, before: nil)) }
            while true {
                if next?.parent == row.parent {
                    gaps.append(Gap(parent: row.parent, before: next?.id))
                    break
                }
                gaps.append(Gap(parent: row.parent, before: nil))
                guard let folder = rows.first(where: { $0.id == row.parent }) else { break }
                row = folder
            }
        }
        guard !nests else { return gaps }
        if let outside = gaps.last, outside.parent == root { return [outside] }
        // Inside a group: before that group.
        return [Gap(parent: root, before: rows[..<cell].last { $0.depth == 0 }?.id)]
    }
}
