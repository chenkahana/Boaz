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
        fileprivate var elements: [SidebarElement.Key: SidebarElement] = [:]
        fileprivate var stocks: [SidebarElement.Key: NSAccessibilityElement] = [:]
        /// A line's menu while it's open. AppKit hangs it under the row's own view, which accessibility doesn't see.
        fileprivate var openMenu: NSMenu?
        /// The lines, and the room under them.
        fileprivate var height: CGFloat { tops.height + SidebarLine.room }
        /// The controls of the header and the divider, by line, there with the line scrolled away too.
        fileprivate var standing: [String: LineParts] = [:]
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
            table.list = self
            SidebarTrial.start(table: LineTable.self, cell: LineCell.self)
            table.dataSource = self
            table.delegate = self
            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.horizontalScrollElasticity = .none
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
            center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
            place.table = self
            drag.placed = { [weak self] in self?.frame(of: $0) }
        }

        func stop() { NotificationCenter.default.removeObserver(self) }

        @objc private func moved() { publish() }

        @objc private func menuOpened(_ note: Notification) {
            guard let menu = note.object as? NSMenu, menu !== NSApp.mainMenu, let event = NSApp.currentEvent,
                  event.type == .rightMouseDown || event.type == .leftMouseDown, let window = table.window,
                  event.window === window,
                  scrollView.contentView.bounds.contains(scrollView.contentView.convert(event.locationInWindow, from: nil))
            else { return }
            openMenu = menu
        }

        @objc private func menuClosed(_ note: Notification) {
            if note.object as? NSMenu === openMenu { openMenu = nil }
        }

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
                    if redraws || cell.line != self.lines[row] { cell.show(self.content(row, cell.parts)) }
                }
            }
            publish()
            if new != old { NSAccessibility.post(element: table, notification: .layoutChanged) }
        }

        private func content(_ row: Int, _ parts: LineParts) -> SidebarLineView {
            SidebarLineView(line: lines[row], looks: looks, model: model, browser: browser, drag: drag, parts: parts)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { lines[row].height }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            // A tab's view is used again for a tab, the other few kinds have their own.
            let kind = NSUserInterfaceItemIdentifier(lines[row].item == nil ? lines[row].id : "item")
            let cell = tableView.makeView(withIdentifier: kind, owner: nil) as? LineCell ?? LineCell(rootView: content(row, LineParts()))
            cell.identifier = kind
            if lines[row].item == nil { standing[lines[row].id] = cell.parts }
            if cell.line != lines[row] || cell.looks != looks { cell.show(content(row, cell.parts)) }
            if SidebarTrial.name == "cellhidden" { cell.setAccessibilityHidden(true) }
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SidebarTrial.traces ? LineRow() : nil }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            if SidebarTrial.name == "rowlabel" { rowView.setAccessibilityLabel("ROW") }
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

// MARK: Accessibility

/// What VoiceOver and UI tests see of the list: a named element for every line, in view or not, made from the lines
/// themselves. The rows' own views only draw. Reading the list through them made a view for each tab out of view, and
/// SwiftUI's elements inside them lost their frames for seconds at a time.
private final class SidebarElement: NSAccessibilityElement, @MainActor NSAccessibilityGroup {
    enum Key: Hashable {
        case line(String)
        case newTab
        /// A control in a line (`LinePart`).
        case part(line: String, id: String)

        var line: String {
            switch self {
            case .line(let line), .part(let line, _): line
            case .newTab: SidebarLine.todayID
            }
        }
    }

    struct Voice {
        var role = NSAccessibility.Role.button
        var label: String?
        var identifier = ""
        var value: String?
        var help: String?
        var selected = false
        var enabled = true
        /// In the table.
        var frame = CGRect.zero
        var press: (() -> Void)?
        var actions: [RowVoice.Action] = []
    }

    let key: Key
    private weak var list: SidebarTable.Coordinator?
    private var voice: Voice? { list?.voice(of: key) }

    init(_ key: Key, in list: SidebarTable.Coordinator) {
        self.key = key
        self.list = list
        super.init()
    }

    @available(*, unavailable)
    nonisolated override init() { fatalError("init() has not been implemented") }

    /// AppKit declares some of these for the main actor and some for none; it asks all of them there.
    nonisolated private func answer<Answer>(_ call: String = #function, _ work: @MainActor (SidebarElement) -> Answer) -> Answer {
        nonisolated(unsafe) let element = self
        nonisolated(unsafe) var answer: Answer?
        MainActor.assumeIsolated {
            SidebarTrial.note(call, "\(element.key)")
            answer = work(element)
        }
        return answer!
    }

    nonisolated override func isAccessibilityElement() -> Bool { true }
    nonisolated override func accessibilityRole() -> NSAccessibility.Role? { answer { $0.voice?.role } }
    nonisolated override func accessibilityLabel() -> String? { answer { $0.voice?.label } }
    nonisolated override func accessibilityIdentifier() -> String { answer { $0.voice?.identifier ?? "" } }
    nonisolated override func accessibilityValue() -> Any? { answer { $0.voice?.value } }
    nonisolated override func accessibilityHelp() -> String? { answer { $0.voice?.help } }
    nonisolated override func isAccessibilitySelected() -> Bool { answer { $0.voice?.selected ?? false } }
    nonisolated override func isAccessibilityEnabled() -> Bool { answer { $0.voice?.enabled ?? false } }
    nonisolated override func accessibilityChildren() -> [Any]? { answer { $0.list?.children(of: $0.key) } }
    nonisolated override func accessibilityParent() -> Any? { answer { $0.list?.parent(of: $0.key) } }
    nonisolated override func accessibilityWindow() -> Any? { answer { $0.list?.table.window } }
    nonisolated override func accessibilityTopLevelUIElement() -> Any? { answer { $0.list?.table.window } }

    nonisolated override func accessibilityFrame() -> NSRect {
        answer { element in
            guard let list = element.list, let voice = element.voice else { return .zero }
            return NSAccessibility.screenRect(fromView: list.table, rect: voice.frame)
        }
    }

    nonisolated override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        answer { element in
            SidebarTrial.name == "noactions" ? nil : element.voice?.actions.map { action in
                NSAccessibilityCustomAction(name: action.name) {
                    action.run()
                    return true
                }
            }
        }
    }

    nonisolated override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == NSSelectorFromString("accessibilityPerformPress") { return answer { $0.voice?.press != nil } }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    nonisolated override func accessibilityPerformPress() -> Bool {
        answer { element in
            guard let voice = element.voice, voice.enabled, let press = voice.press else { return false }
            press()
            return true
        }
    }

    nonisolated override func accessibilityPerformShowMenu() -> Bool { answer { $0.list?.showMenu(of: $0.key) ?? false } }

    /// VoiceOver's cursor brings the line into view.
    nonisolated override func setAccessibilityFocused(_ focused: Bool) {
        if focused { answer { element in element.list?.bringIntoView(element.key) ?? () } }
    }
}

extension SidebarTable.Coordinator {
    private func element(_ key: SidebarElement.Key) -> SidebarElement {
        if let element = elements[key] { return element }
        let element = SidebarElement(key, in: self)
        elements[key] = element
        return element
    }

    /// The controls of a line, first to last.
    private func parts(of line: String) -> [LinePart] {
        guard let row = tops.rows[line] else { return [] }
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? LineCell
        guard let parts = cell?.parts ?? standing[line] else { return [] }
        return parts.all.values.filter { $0.line == line }
            .map { part in
                LinePart(id: part.id, line: line, label: part.label, value: part.value, isText: part.isText,
                         enabled: part.enabled, frame: cell?.convert(part.frame, to: table) ?? part.frame.offsetBy(dx: 0, dy: tops.tops[row]),
                         press: cell == nil ? { [weak self] in self?.pressOutOfView(part) } : part.press)
            }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    /// What it opens hangs on its view: that comes back first.
    private func pressOutOfView(_ part: LinePart) {
        guard let row = tops.rows[part.line] else { return }
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { part.press() }
    }

    private func partElements(of line: String) -> [SidebarElement] {
        parts(of: line).map { element(.part(line: line, id: $0.id)) }
    }

    fileprivate func children() -> [SidebarElement] {
        elements = elements.filter { tops.rows[$0.key.line] != nil }
        return lines.flatMap { line -> [SidebarElement] in
            switch line.kind {
            case .header: [element(.line(line.id))]
            case .today: partElements(of: line.id) + [element(.newTab)]
            case .slot, .gap: []
            case .item: [element(.line(line.id))] + partElements(of: line.id)
            }
        }
    }

    fileprivate func children(of key: SidebarElement.Key) -> [SidebarElement] {
        key == .line(SidebarLine.headerID) && SidebarTrial.name != "noparts" ? partElements(of: SidebarLine.headerID) : []
    }

    fileprivate func parent(of key: SidebarElement.Key) -> Any {
        if case .part(SidebarLine.headerID, _) = key { return element(.line(SidebarLine.headerID)) }
        return table
    }

    fileprivate func voice(of key: SidebarElement.Key) -> SidebarElement.Voice? {
        guard let row = tops.rows[key.line], lines.indices.contains(row) else { return nil }
        let line = lines[row]
        var voice = SidebarElement.Voice()
        voice.frame = CGRect(x: 0, y: tops.tops[row], width: table.bounds.width, height: SidebarStyle.rowHeight)
        switch key {
        case .newTab:
            voice.label = "New Tab"
            voice.help = model.keyBindings.hint("New Tab", .newTab)
            voice.frame.origin.y += SidebarLine.dividerHeight
            voice.press = { [browser] in browser.commandMode = .newTab }
        case .part(_, let id):
            guard let part = parts(of: line.id).first(where: { $0.id == id }) else { return nil }
            voice.frame = part.frame
            voice.identifier = id
            if part.isText {
                voice.role = .staticText
                voice.label = part.label
                voice.value = part.label
            } else {
                voice.label = part.label
                voice.value = id == "sidebar.switchSpace" && UITestRotor.probes ? UITestRotor.shared.shown : part.value
                voice.enabled = part.enabled
                voice.press = part.press
            }
        case .line:
            if line.kind == .header {
                voice.role = .group
                voice.label = looks?.space.title
                voice.identifier = "sidebar.spaceHeader"
                break
            }
            guard case .item(let item, let section, let liveFolder, _) = line.kind else { return nil }
            let row = RowVoice(item: item, section: section, liveFolder: liveFolder, model: model, browser: browser)
            voice.label = row.label
            voice.value = row.value
            voice.identifier = row.identifier
            voice.help = row.help
            voice.selected = browser.isOpenRow(item) || (item.kind == .tab && browser.tabSelection.ids.contains(item.id))
            // Up to its own buttons, which are elements beside it.
            let end = parts(of: line.id).map { $0.frame.minX - 8 }.min() ?? voice.frame.maxX - 4
            voice.frame.size.width = max(end, 0)
            voice.actions = row.actions
            voice.press = { [model, browser] in
                if item.kind == .folder {
                    withAnimation(SidebarStyle.motion) { model.toggleExpanded(item) }
                } else {
                    browser.click(item)
                }
            }
        }
        return voice
    }

    /// Diagnostic: the same list in AppKit's own elements, each told what to say.
    fileprivate func stock() -> [NSAccessibilityElement] {
        let new = children().filter { stocks[$0.key] == nil }
        for element in new {
            let voice = self.voice(of: element.key), plain = NSAccessibilityElement()
            plain.setAccessibilityRole(voice?.role)
            plain.setAccessibilityLabel(voice?.label)
            plain.setAccessibilityParent(table)
            plain.setAccessibilityFrame(NSAccessibility.screenRect(fromView: table, rect: voice?.frame ?? .zero))
            stocks[element.key] = plain
        }
        return children().compactMap { stocks[$0.key] }
    }

    /// What a line's own view is called.
    fileprivate func name(of line: SidebarLine) -> String {
        switch line.kind {
        case .today: "Today"
        case .slot, .gap: "Drop here"
        case .header, .item: voice(of: .line(line.id))?.label ?? ""
        }
    }

    /// Diagnostic: the lines in view as their own views.
    fileprivate func mixed() -> [Any] {
        children().map { element in
            guard case .line(let id) = element.key, let row = tops.rows[id],
                  let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? LineCell else { return element }
            return cell
        }
    }

    fileprivate func bringIntoView(_ key: SidebarElement.Key) {
        if let row = tops.rows[key.line] { table.scrollRowToVisible(row) }
    }

    /// The menu a right click there opens.
    fileprivate func showMenu(of key: SidebarElement.Key) -> Bool {
        bringIntoView(key)
        guard let window = table.window, let place = voice(of: key)?.frame,
              let event = NSEvent.mouseEvent(with: .rightMouseDown, location: table.convert(CGPoint(x: place.midX, y: place.midY), to: nil),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                             pressure: 1) else { return false }
        // The menu runs until it closes: the one asking doesn't wait for that.
        Task { @MainActor in window.sendEvent(event) }
        return true
    }

    fileprivate func hit(_ point: CGPoint) -> Any? {
        for element in children() where element.accessibilityFrame().contains(point) {
            return children(of: element.key).first { $0.accessibilityFrame().contains(point) } ?? element
        }
        return nil
    }
}

/// VoiceOver jumps straight to a pinned or a Today tab, as Safari's tab rotors do, in view or not.
extension SidebarTable.Coordinator: @MainActor NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor parameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let divider = tops.rows[SidebarLine.todayID] else { return nil }
        let wanted = parameters.filterString
        let rows = lines.indices.filter { row in
            guard let item = lines[row].item, lines[row].depth == 0, (row < divider) == (rotor.label == "Pinned") else { return false }
            return wanted.isEmpty || title(item).localizedCaseInsensitiveContains(wanted)
        }
        let at = (parameters.currentItem?.targetElement as? SidebarElement).flatMap { tops.rows[$0.key.line] }
        let next = switch parameters.searchDirection {
        case .previous: at.map { at in rows.last { $0 < at } } ?? rows.last
        default: at.map { at in rows.first { $0 > at } } ?? rows.first
        }
        guard let next, let item = lines[next].item else { return nil }
        table.scrollRowToVisible(next)
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: element(.line(lines[next].id)))
        result.customLabel = item.kind == .folder && next > divider ? "\(item.title ?? Sidebar.newGroupTitle), group" : title(item)
        return result
    }

    private func title(_ item: SidebarItem) -> String {
        RowVoice(item: item, section: nil, liveFolder: nil, model: model, browser: browser).title
    }
}

/// Rows act on their own clicks, so the table takes neither a selection nor the keyboard.
private final class LineTable: NSTableView {
    var rotors: [NSAccessibilityCustomRotor] = []
    weak var list: SidebarTable.Coordinator?

    override var acceptsFirstResponder: Bool { false }

    /// The room under the last line is the table's own. As the scroll view's inset it took every click over it, whatever
    /// row was there: the lowest tabs in view had no menu.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: max(newSize.height, list?.height ?? 0)))
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] { SidebarTrial.name == "norotors" ? [] : rotors }
    // Not a table to VoiceOver, whose rows and cells would be the views: a list of tabs.
    override func accessibilityRole() -> NSAccessibility.Role? {
        SidebarTrial.old("role") ? super.accessibilityRole() : .group
    }
    override func accessibilityChildren() -> [Any]? {
        if SidebarTrial.old("kids") { return super.accessibilityChildren() }
        SidebarTrial.note("children", "table")
        if SidebarTrial.name == "nokids" { return [] }
        guard let list else { return nil }
        if SidebarTrial.name == "stock" { return list.stock() }
        if SidebarTrial.name == "mixed" { return list.mixed() }
        var all: [Any] = list.children()
        if SidebarTrial.name == "noparts" { all = list.children().filter { if case .part = $0.key { false } else { true } } }
        if let menu = list.openMenu { all.append(menu) }
        enumerateAvailableRowViews { row, _ in
            if let popover = (row.view(atColumn: 0) as? LineCell)?.parts.popover, popover.isVisible { all.append(popover) }
        }
        return all
    }
    nonisolated override func accessibilityCell(forColumn column: Int, row: Int) -> Any? {
        nonisolated(unsafe) var found: Any?
        MainActor.assumeIsolated {
            SidebarTrial.asked("table's cell")
            found = SidebarTrial.name == "rowgone" ? nil : super.accessibilityCell(forColumn: column, row: row)
        }
        return found
    }
    /// The table's own rows and columns are only how it draws: offered too, each is an element without a name.
    nonisolated override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        !SidebarTrial.old("selectors") && SidebarTrial.name != "allselectors" && Self.drawing.contains(NSStringFromSelector(selector)) ? false : super.isAccessibilitySelectorAllowed(selector)
    }
    nonisolated private static let drawing: Set<String> = [
        "accessibilityRows", "accessibilityVisibleRows", "accessibilitySelectedRows", "accessibilityColumns",
        "accessibilityVisibleColumns", "accessibilitySelectedColumns", "accessibilityVisibleCells", "accessibilitySelectedCells",
        "accessibilityVisibleChildren", "accessibilitySelectedChildren", "accessibilityContents", "accessibilityHeader",
        "accessibilityRowCount", "accessibilityColumnCount",
    ]
    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        if SidebarTrial.old("hit") || SidebarTrial.name == "nohit" { return super.accessibilityHitTest(point) }
        nonisolated(unsafe) var found: Any?
        MainActor.assumeIsolated { SidebarTrial.note("hit \(point)", "table"); found = list?.hit(point) ?? self }
        return found
    }
}

/// Diagnostic: says who asks a row view, and with `rowoff` and `rowgone` is not there to accessibility.
private final class LineRow: NSTableRowView {
    private var off: Bool { ["rowoff", "rowgone"].contains(SidebarTrial.name) }

    override func isAccessibilityElement() -> Bool {
        SidebarTrial.asked("row is element")
        return off ? false : super.isAccessibilityElement()
    }
    nonisolated override func isAccessibilityHidden() -> Bool {
        MainActor.assumeIsolated { off ? true : super.isAccessibilityHidden() }
    }
    override func accessibilityRole() -> NSAccessibility.Role? {
        SidebarTrial.asked("row role")
        return super.accessibilityRole()
    }
    nonisolated override func accessibilityLabel() -> String? {
        MainActor.assumeIsolated {
            SidebarTrial.asked("row label")
            return super.accessibilityLabel()
        }
    }
    override func accessibilityChildren() -> [Any]? {
        SidebarTrial.asked("row children")
        return off ? [] : super.accessibilityChildren()
    }
}

private final class LineCell: NSHostingView<SidebarLineView> {
    let parts: LineParts
    var line: SidebarLine { rootView.line }
    var looks: SidebarTable.Looks? { rootView.looks }

    required init(rootView: SidebarLineView) {
        parts = rootView.parts
        super.init(rootView: rootView)
        parts.cell = self
        // The table sizes it, wherever the window's title bar is.
        sizingOptions = []
        safeAreaRegions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The table speaks for its lines (`SidebarElement`), and lists those, not the cells. AppKit keeps a cell element of
    // its own for every row all the same, and offers that one, without a name, unless the row's view is an element.
    private var list: SidebarTable.Coordinator? {
        var view = superview
        while let next = view, !(next is LineTable) { view = next.superview }
        return (view as? LineTable)?.list
    }
    override func isAccessibilityElement() -> Bool {
        SidebarTrial.name == "unnamed" ? false : SidebarTrial.old("cell") ? super.isAccessibilityElement() : true
    }
    nonisolated override func accessibilityLabel() -> String? {
        MainActor.assumeIsolated { list?.name(of: line) }
    }
    override func accessibilityRole() -> NSAccessibility.Role? {
        SidebarTrial.old("cell") ? super.accessibilityRole() : .group
    }
    override func accessibilityChildren() -> [Any]? {
        SidebarTrial.old("cell") ? super.accessibilityChildren() : nil
    }
    func show(_ content: SidebarLineView) { rootView = content }
}

/// A line in its table cell, with what it reads of the sidebar's environment. Never the whole of it: the cell has its
/// own state in there, accessibility's included, and an old copy of the sidebar's leaves its elements without a frame.
struct SidebarLineView: View {
    let line: SidebarLine
    let looks: SidebarTable.Looks?
    let model: MacModel
    let browser: BrowserState
    let drag: TileDrag
    let parts: LineParts

    var body: some View {
        if let looks {
            content(looks)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .foregroundStyle(looks.ink.primary, looks.ink.secondary)
                .environment(model)
                .environment(browser)
                .environment(drag)
                // The table speaks for the line. Its own elements, in no list, were still found, without a name.
                .accessibilityHidden(SidebarTrial.name != "shown" && !SidebarTrial.old("view"))
                .coordinateSpace(.named(LinePlace.space))
                .environment(\.linePlace, LinePlace(parts: parts, line: line.id))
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
