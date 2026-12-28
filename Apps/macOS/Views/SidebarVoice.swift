import BoazKit
import SwiftUI

/// What accessibility says of a tab's or a folder's row, and does with it.
struct RowVoice {
    let item: SidebarItem
    let section: SidebarItem.ContainerKind?
    let liveFolder: SidebarItem?
    let model: MacModel
    let browser: BrowserState

    private var isGroup: Bool { item.kind == .folder && model.isGroup(item) }
    /// A pinned or favorite tab: closing it only unloads it.
    private var pinned: Bool { section == .pinned || section == .favorites }

    /// This tab's status in its live folder, if it is one of a live folder's tabs.
    private var liveStatus: LiveFolderState.ItemStatus?? {
        guard item.kind == .tab, let liveFolder else { return nil }
        return .some(LiveFolderRefresher.shared.state(of: liveFolder)?.items[item.id])
    }

    var title: String {
        if item.kind == .folder { return item.title ?? "Folder" }
        let live = browser.isPrivate(item) ? nil : item.title
        return live ?? item.url?.host() ?? "New Tab"
    }

    /// "<name>, group, N tabs" for a group; the title otherwise.
    var label: String {
        guard isGroup else { return title }
        let count = model.sidebar.children(of: item.id).count { $0.kind == .tab }
        return count == 0 ? "\(title), group, empty" : String(inflecting: "\(title), group, ^[\(count) tab](inflect: true)")
    }

    var value: String {
        item.kind == .folder ? (item.isExpanded ? "Expanded" : "Collapsed") : liveStatus.map { LivePullIcon.label($0) } ?? ""
    }

    var identifier: String {
        isGroup ? "sidebar.group.\(title)" : item.kind == .folder ? "sidebar.folder.\(title)"
            : liveStatus.map { LivePullIcon.identifier($0) } ?? ""
    }

    var help: String { liveStatus??.detail ?? "" }

    struct Action {
        let name: String
        let run: () -> Void
    }

    /// The row's everyday actions in VoiceOver's Actions rotor, not only behind the context menu.
    var actions: [Action] {
        let (item, model, browser) = (item, model, browser)
        if item.kind == .tab {
            var actions = [Action(name: pinned ? "Unload" : "Archive") { browser.close(item) }]
            if pinned, liveFolder == nil { actions.append(Action(name: "Remove") { browser.remove(item) }) }
            if !browser.isPrivate(item) {
                actions.append(Action(name: section == .pinned ? "Unpin Tab" : "Pin Tab") { browser.togglePin(item) })
                actions.append(Action(name: "Rename") { browser.rename = .init(target: .item(item), text: item.title ?? "") })
            }
            actions.append(Action(name: "Open in Split View") { browser.openInSplit(item) })
            actions.append(Action(name: browser.tabSelection.ids.contains(item.id) ? "Remove from Selection" : "Add to Selection") {
                browser.toggleSelected(item)
            })
            return actions
        }
        guard isGroup else { return [] }
        return [
            Action(name: item.isExpanded ? "Collapse" : "Expand") { withAnimation(SidebarStyle.motion) { model.toggleExpanded(item) } },
            Action(name: "Rename") { browser.rename = .init(target: .item(item), text: item.title ?? "") },
            Action(name: "Ungroup") { model.ungroup(item) },
            Action(name: "Archive Group") { withAnimation(SidebarStyle.motion) { model.archiveGroup(item) } },
        ]
    }
}

/// A control inside a line of the space's table: the table speaks for its lines, and asks these for the rest.
struct LinePart {
    let id: String
    let line: String
    let label: String
    let value: String
    let isText: Bool
    let enabled: Bool
    /// In the line's own view.
    let frame: CGRect
    let press: () -> Void
}

/// The controls in one of the table's cells.
final class LineParts {
    var all: [String: LinePart] = [:]
    /// The cell, which the table takes away while its line is out of view. Its controls are still the line's.
    weak var cell: NSView?
    /// The window of a popover open from the line.
    weak var popover: NSWindow?
}

struct LinePlace {
    /// The line's own space.
    nonisolated static let space = "sidebar.line"
    let parts: LineParts
    let line: String
}

extension EnvironmentValues {
    /// The table's line a view is in, if any.
    @Entry var linePlace: LinePlace?
}

private struct LinePartReporter: ViewModifier {
    @Environment(\.linePlace) private var place
    @Environment(\.isEnabled) private var enabled
    let id: String
    let label: String
    let value: String
    let isText: Bool
    let press: () -> Void
    @State private var frame = CGRect.zero

    func body(content: Content) -> some View {
        if let place {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LinePlace.space)) } action: {
                    frame = $0
                    tell(place, $0)
                }
                .onChange(of: [label, value, enabled ? "on" : "off"]) { tell(place, frame) }
                .onDisappear { if place.parts.cell?.window != nil { place.parts.all[place.line + id] = nil } }
        } else {
            content
        }
    }

    private func tell(_ place: LinePlace, _ frame: CGRect) {
        place.parts.all[place.line + id] = LinePart(id: id, line: place.line, label: label, value: value, isText: isText,
                                                    enabled: enabled, frame: frame, press: press)
    }
}

extension View {
    /// Tells the space's table of a control in one of its lines. Does nothing anywhere else.
    func linePart(_ id: String, label: String, value: String = "", isText: Bool = false,
                  press: @escaping () -> Void = {}) -> some View {
        modifier(LinePartReporter(id: id, label: label, value: value, isText: isText, press: press))
    }
}

extension View {
    /// A popover's content, opened from a line of the space's table, which lists it: the line's own view isn't there to
    /// accessibility. Its controls are its own, not the line's.
    func linePopover() -> some View { modifier(LinePopover()) }
}

private struct LinePopover: ViewModifier {
    @Environment(\.linePlace) private var place

    func body(content: Content) -> some View {
        content.environment(\.linePlace, nil).background { if let place { Reader(parts: place.parts) } }
    }

    private struct Reader: NSViewRepresentable {
        let parts: LineParts

        func makeNSView(context: Context) -> ReaderView { ReaderView(parts: parts) }
        func updateNSView(_ view: ReaderView, context: Context) {}
    }

    private final class ReaderView: NSView {
        private let parts: LineParts

        init(parts: LineParts) {
            self.parts = parts
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            parts.popover = window
        }
    }
}
