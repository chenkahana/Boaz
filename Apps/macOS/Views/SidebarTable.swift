import AppKit
import BoazKit
import SwiftUI

/// One line of a space's list, top to bottom. An open folder's tabs are lines of their own.
struct SidebarLine: Identifiable, Equatable {
    enum Kind: Equatable {
        case header
        /// The line between Pinned and Today, and the New Tab row under it.
        case today(hasTabs: Bool)
        /// Where a held favorite lands at the top of Pinned or Today.
        case slot
        /// Where a held row lands.
        case gap
        /// `hint`: an open empty group, with its "Drag tabs here" under it.
        case item(SidebarItem, section: SidebarItem.ContainerKind?, liveFolder: SidebarItem?, hint: Bool)
    }

    let id: String
    let kind: Kind
    var depth = 0

    /// With the space under it.
    var height: CGFloat {
        let row = SidebarStyle.rowHeight + SidebarStyle.rowSpacing
        return switch kind {
        case .today: Self.dividerHeight + row
        case .item(_, _, _, hint: true): row * 2
        default: row
        }
    }

    /// What VoiceOver calls the line; nil for the header, which is the space's.
    var name: String? {
        switch kind {
        case .header: nil
        case .today: "Today"
        case .slot, .gap: "Room for the tab you're moving"
        case .item(let item, _, _, _): item.title ?? item.url?.host() ?? (item.kind == .folder ? "Folder" : "New Tab")
        }
    }

    var item: SidebarItem? { if case .item(let item, _, _, _) = kind { item } else { nil } }
}

/// Where a list's lines are, from its top.
struct SidebarLineTops {
    private(set) var rows: [String: Int] = [:]
    private(set) var tops: [CGFloat] = []
    private(set) var height: CGFloat = 0

    init(_ lines: [SidebarLine] = []) {
        tops.reserveCapacity(lines.count)
        for (row, line) in lines.enumerated() {
            rows[line.id] = row
            tops.append(height)
            height += line.height
        }
    }

    func top(of id: String) -> CGFloat? { rows[id].map { tops[$0] } }
}

/// What the views around the table follow of its scrolling, and their way to it.
@MainActor @Observable final class SidebarTablePlace {
    fileprivate(set) var scrolled: CGFloat = 0
    /// Rows continue below the visible list. The room under the last row doesn't count.
    fileprivate(set) var moreBelow = false
    @ObservationIgnored fileprivate weak var table: SidebarTable.Coordinator?

    /// False once the list is at its end.
    func scroll(by step: CGFloat) -> Bool { table?.scroll(by: step) ?? false }
    func publish() { table?.publish() }
}

/// The text colors a hosted row draws with: `foregroundStyle` can't be read back from the environment.
struct SidebarInk: Equatable {
    var primary = Color.primary
    var secondary = Color.secondary
}

extension EnvironmentValues {
    @Entry var sidebarInk = SidebarInk()
}

/// A space's list as a table that makes views only for the lines in view, and uses them again as it scrolls or fills.
/// A link burst then costs what the window shows, not what the list holds.
struct SidebarTable: NSViewRepresentable {
    let space: Space
    let tint: Color
    let lines: [SidebarLine]
    let tops: SidebarLineTops
    let place: SidebarTablePlace
    let drag: TileDrag
    let model: MacModel
    let browser: BrowserState

    /// What a row draws with besides its line. A row redraws when this changes.
    struct Looks: Equatable {
        let space: Space
        let tint: Color
        let ink: SidebarInk
        let textSize: CGFloat
        let merges, onDark, inGlass, acceptsClicks, reduceMotion: Bool
        let scheme, pageScheme: ColorScheme
        let contrast: ColorSchemeContrast
    }

    func makeCoordinator() -> Coordinator { Coordinator(place: place, drag: drag, model: model, browser: browser) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let environment = context.environment
        let looks = Looks(space: space, tint: tint, ink: environment.sidebarInk, textSize: environment.sidebarTextSize,
                          merges: environment.selectionMergesIntoPage, onDark: environment.glassBeadsOnDark,
                          inGlass: environment.insideGlassPanel,
                          acceptsClicks: environment.sidebarAcceptsClicks,
                          reduceMotion: environment.accessibilityReduceMotion, scheme: environment.colorScheme,
                          pageScheme: environment.pageColorScheme, contrast: environment.colorSchemeContrast)
        context.coordinator.show(lines, tops: tops, looks: looks,
                                 animated: !looks.reduceMotion && !context.transaction.disablesAnimations)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let scrollView = NSScrollView()
        fileprivate let table = LineTable()
        private let place: SidebarTablePlace
        private let drag: TileDrag
        fileprivate var lines: [SidebarLine] = []
        private var tops = SidebarLineTops()
        private var looks: Looks?
        private let model: MacModel
        private let browser: BrowserState

        init(place: SidebarTablePlace, drag: TileDrag, model: MacModel, browser: BrowserState) {
            self.model = model
            self.browser = browser
            self.place = place
            self.drag = drag
            super.init()
            let column = NSTableColumn(identifier: .init("line"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.headerView = nil
            table.style = .plain
            table.rowSizeStyle = .custom
            table.intercellSpacing = .zero
            table.backgroundColor = .clear
            table.gridStyleMask = []
            table.selectionHighlightStyle = .none
            table.focusRingType = .none
            table.allowsColumnReordering = false
            table.allowsTypeSelect = false
            table.usesAutomaticRowHeights = false
            table.setAccessibilityLabel("Tabs")
            table.rotors = ["Pinned", "Today"].map { NSAccessibilityCustomRotor(label: $0, itemSearchDelegate: self) }
            table.dataSource = self
            table.delegate = self
            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.horizontalScrollElasticity = .none
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets.bottom = SidebarLine.room
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            place.table = self
            drag.placed = { [weak self] in self?.frame(of: $0) }
        }

        func stop() { NotificationCenter.default.removeObserver(self) }

        @objc private func moved() { publish() }

        @objc private func resized() {
            let width = scrollView.contentView.bounds.width
            if let column = table.tableColumns.first, column.width != width { column.width = width }
            publish()
        }

        // MARK: Lines

        func show(_ new: [SidebarLine], tops: SidebarLineTops, looks: Looks, animated: Bool) {
            let old = lines
            let redraws = looks != self.looks
            guard new != old || redraws else { return }
            lines = new
            self.tops = tops
            self.looks = looks
            if old.isEmpty {
                table.reloadData()
            } else {
                var gone = IndexSet(), come = IndexSet()
                for change in new.map(\.id).difference(from: old.map(\.id)) {
                    switch change {
                    case .remove(let row, _, _): gone.insert(row)
                    case .insert(let row, _, _): come.insert(row)
                    }
                }
                if !gone.isEmpty || !come.isEmpty {
                    // Many at once just appear, as a burst of links does.
                    let slides = animated && gone.count + come.count <= 24
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = slides ? 0.2 : 0
                        table.beginUpdates()
                        table.removeRows(at: gone, withAnimation: slides ? .effectFade : [])
                        table.insertRows(at: come, withAnimation: slides ? .effectFade : [])
                        table.endUpdates()
                    }
                }
                let heights = Dictionary(old.map { ($0.id, $0.height) }, uniquingKeysWith: { first, _ in first })
                let resized = IndexSet(new.indices.filter { row in heights[new[row].id].map { $0 != new[row].height } ?? false })
                if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
                table.enumerateAvailableRowViews { rowView, row in
                    guard let cell = rowView.view(atColumn: 0) as? LineCell, self.lines.indices.contains(row) else { return }
                    if redraws || cell.line != self.lines[row] { cell.show(self.content(row)) }
                }
            }
            publish()
        }

        private func content(_ row: Int) -> SidebarLineView {
            SidebarLineView(line: lines[row], looks: looks, model: model, browser: browser, drag: drag)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { lines[row].height }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            // A tab's view is used again for a tab, the other few kinds have their own.
            let kind = NSUserInterfaceItemIdentifier(lines[row].item == nil ? lines[row].id : "item")
            let cell = tableView.makeView(withIdentifier: kind, owner: nil) as? LineCell ?? LineCell(rootView: content(row))
            cell.identifier = kind
            cell.press = { [weak self, weak cell] in
                guard let self, let item = cell?.line.item, let browser = drag.browser else { return }
                if item.kind == .folder { browser.model.toggleExpanded(item) } else { browser.click(item) }
            }
            if cell.line != lines[row] || cell.looks != looks { cell.show(content(row)) }
            return cell
        }

        // MARK: Place

        /// A line's place in the sidebar (`TileDrag.space`).
        private func frame(at top: CGFloat, height: CGFloat = SidebarStyle.rowHeight, indent: CGFloat = 0) -> CGRect {
            CGRect(x: drag.list.minX + indent, y: drag.list.minY + top - place.scrolled,
                   width: drag.list.width - indent, height: height)
        }

        /// Where a press can pick a row up: not on its buttons, which the row's own width leaves out.
        private func frame(of id: String) -> CGRect? {
            guard let row = tops.rows[id] else { return nil }
            var frame = frame(at: tops.tops[row], indent: CGFloat(lines[row].depth) * 14)
            if let width = drag.rows[id]?.width { frame.size.width = min(frame.width, width) }
            return frame
        }

        /// Tells the drag where everything is, and the views around the table how far it's scrolled.
        func publish() {
            guard place.table === self else { return }
            let shown = scrollView.contentView.bounds
            if place.scrolled != shown.minY { place.scrolled = shown.minY }
            let more = shown.maxY < tops.height
            if place.moreBelow != more { place.moreBelow = more }
            guard let divider = tops.top(of: SidebarLine.todayID) else { return }
            let row = SidebarStyle.rowHeight + SidebarStyle.rowSpacing
            drag.pinnedTop = frame(at: row).minY
            drag.todayTop = frame(at: divider + SidebarLine.dividerHeight + row).minY
            drag.pinned = frame(at: 0, height: divider - SidebarStyle.rowSpacing)
            drag.today = frame(at: divider, height: tops.height + SidebarLine.room - divider)
            if let slot = lines.firstIndex(where: { $0.kind == .gap || $0.kind == .slot }) {
                drag.slot = frame(at: tops.tops[slot], indent: CGFloat(lines[slot].depth) * 14)
            }
        }

        func scroll(by step: CGFloat) -> Bool {
            let clip = scrollView.contentView
            let y = min(max(clip.bounds.minY + step, 0), max(tops.height + SidebarLine.room - clip.bounds.height, 0))
            guard y != clip.bounds.minY else { return false }
            clip.scroll(to: CGPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            return true
        }
    }
}

extension SidebarLine {
    static let headerID = "sidebar.line.header"
    static let todayID = "sidebar.line.today"
    /// The divider, with the space under it.
    static let dividerHeight = 40 + SidebarStyle.rowSpacing
    /// Room under the last line to drop a tab last.
    static let room: CGFloat = 80
}

/// VoiceOver jumps straight to a pinned or a Today tab, as Safari's tab rotors do, in view or not.
extension SidebarTable.Coordinator: @MainActor NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor parameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let divider = lines.firstIndex(where: { $0.id == SidebarLine.todayID }) else { return nil }
        let wanted = parameters.filterString
        let rows = lines.indices.filter { row in
            guard lines[row].item != nil, lines[row].depth == 0, (row < divider) == (rotor.label == "Pinned") else { return false }
            return wanted.isEmpty || (lines[row].name ?? "").localizedCaseInsensitiveContains(wanted)
        }
        let at = row(of: parameters.currentItem?.targetElement)
        let next = switch parameters.searchDirection {
        case .previous: at.map { at in rows.last { $0 < at } } ?? rows.last
        default: at.map { at in rows.first { $0 > at } } ?? rows.first
        }
        guard let next, let item = lines[next].item, let cell = cell(inRow: next) else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: cell)
        result.customLabel = item.kind == .folder && next > divider ? "\(item.title ?? Sidebar.newGroupTitle), group" : lines[next].name
        return result
    }

    /// The line an element is in.
    private func row(of element: Any?) -> Int? {
        var next = element
        for _ in 0..<12 {
            if let view = next as? NSView, case let row = table.row(for: view), row >= 0 { return row }
            next = (next as? any NSAccessibilityProtocol)?.accessibilityParent()
        }
        return nil
    }

    /// The row's cell, made and scrolled into view if it wasn't.
    private func cell(inRow row: Int) -> NSView? {
        table.scrollRowToVisible(row)
        return table.view(atColumn: 0, row: row, makeIfNecessary: true)
    }
}

/// Rows act on their own clicks, so the table takes neither a selection nor the keyboard.
private final class LineTable: NSTableView {
    var rotors: [NSAccessibilityCustomRotor] = []

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] { rotors }
    override var acceptsFirstResponder: Bool { false }
}

/// A row's cell: a named element for VoiceOver's rotors to land on, around the row itself.
private final class LineCell: NSView {
    // Left as it is: SwiftUI keeps its elements' frames through this view's own accessibility, so none of it is overridden.
    private let content: NSHostingView<SidebarLineView>
    var line: SidebarLine { content.rootView.line }
    var looks: SidebarTable.Looks? { content.rootView.looks }
    var press: (() -> Void)?

    init(rootView: SidebarLineView) {
        content = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        // The table sizes it, wherever the window's title bar is.
        content.sizingOptions = []
        content.safeAreaRegions = []
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        content.frame = bounds
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { line.name ?? looks?.space.title }
    // DIAGNOSTIC: where SwiftUI's elements in the cell say they are, and what brings a lost place back.
    static let probes = true
    private var history: [String] = []

    private func ask(_ element: Any, _ name: String) -> Any? {
        guard let object = element as? NSObject, object.responds(to: NSSelectorFromString(name)) else { return nil }
        return object.value(forKey: name)
    }

    private func elements() -> [Any] {
        var found: [Any] = []
        var waiting: [Any] = content.accessibilityChildren() ?? []
        while let next = waiting.popLast(), found.count < 30 {
            found.append(next)
            waiting += ask(next, "accessibilityChildren") as? [Any] ?? []
        }
        return found
    }

    private func places(_ elements: [Any]) -> String {
        elements.map { element in
            guard let frame = (ask(element, "accessibilityFrame") as? NSValue)?.rectValue else { return "?" }
            return frame.isEmpty ? "EMPTY" : "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))"
        }.joined(separator: " ")
    }

    private var known: [Any] = []

    override func accessibilityIdentifier() -> String {
        guard Self.probes, line.item == nil || line.name == "Today Tab" else { return "" }
        var steps = "found [\(places(known))]"
        known = elements()
        steps += " walked [\(places(known))]"
        if steps.contains("EMPTY") {
            content.needsLayout = true
            content.layoutSubtreeIfNeeded()
            steps += " laid out [\(places(known))]"
            content.display()
            steps += " drawn [\(places(known))]"
            content.rootView = content.rootView
            content.layoutSubtreeIfNeeded()
            steps += " set again [\(places(elements()))]"
        }
        let named = known.map { "\(ask($0, "accessibilityLabel") as? String ?? "-")" }.joined(separator: ",")
        history.append("\(Int(Date().timeIntervalSince1970 * 1000) % 1_000_000) \(steps)")
        history = history.suffix(4)
        return "cell \(line.id) has \(named), hidden \(content.isHiddenOrHasHiddenAncestor), alpha \(content.alphaValue), "
            + "layer \(content.layer != nil) | \(history.joined(separator: " | "))"
    }

    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }

    func show(_ line: SidebarLineView) { content.rootView = line }
}

/// A line in its table cell, with what it reads of the sidebar's environment. Never the whole of it: the cell has its
/// own state in there, accessibility's included, and an old copy of the sidebar's leaves its elements without a frame.
struct SidebarLineView: View {
    let line: SidebarLine
    let looks: SidebarTable.Looks?
    let model: MacModel
    let browser: BrowserState
    let drag: TileDrag

    var body: some View {
        if let looks {
            content(looks)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .foregroundStyle(looks.ink.primary, looks.ink.secondary)
                .environment(model)
                .environment(browser)
                .environment(drag)
                .environment(\.colorScheme, looks.scheme)
                .environment(\.pageColorScheme, looks.pageScheme)
                .environment(\.sidebarTextSize, looks.textSize)
                .environment(\.sidebarInk, looks.ink)
                .environment(\.selectionMergesIntoPage, looks.merges)
                .environment(\.glassBeadsOnDark, looks.onDark)
                .environment(\.insideGlassPanel, looks.inGlass)
                .environment(\.sidebarAcceptsClicks, looks.acceptsClicks)
                // A cell used again starts over, without the last row's hover.
                .id(line.id)
        }
    }

    @ViewBuilder private func content(_ looks: SidebarTable.Looks) -> some View {
        switch line.kind {
        case .header: SpaceHeader(space: looks.space)
        case .today(let hasTabs):
            VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                TodayDivider(space: looks.space, hasTabs: hasTabs)
                NewTabRow()
            }
        case .slot: Color.clear.accessibilityHidden(true)
        case .gap: RowGap(depth: line.depth, tint: looks.tint)
        case .item(let item, let section, let liveFolder, let hint):
            VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                ListedRow(item: item, depth: line.depth, tint: looks.tint, section: section, liveFolder: liveFolder)
                if hint { EmptyGroupRow(depth: line.depth + 1) }
            }
        }
    }
}

/// The open tabs' places, for the selection drawn behind the list (`OpenTabIndicator`). The table's rows can't tell it
/// themselves: they are in views of their own.
struct OpenRowMarks: View {
    struct Mark: Identifiable {
        /// The row: a tab, or a collapsed group holding the open one.
        let id: String
        let tabID: String
        let top: CGFloat
    }

    let marks: [Mark]
    let place: SidebarTablePlace

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(marks) { mark in
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: SidebarStyle.rowHeight)
                    .anchorPreference(key: OpenTabAnchors.self, value: .bounds) {
                        OpenTabAnchors(tabs: [.init(id: mark.id, tabID: mark.tabID, bounds: $0)])
                    }
                    .offset(y: mark.top - place.scrolled)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
