import AppKit
import BoazKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Drag payload for sidebar items; anything else dropped (a link) becomes a new tab.
nonisolated enum SidebarDrag {
    static let prefix = "boaz-item:"
    static func payload(_ item: SidebarItem) -> String { prefix + item.id }
    static func itemID(_ payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }

    /// Boaz's own drag type: only Boaz reads it, so another app never sees the item's id.
    static let itemType = UTType(exportedAs: "com.chenkahana.boaz.sidebar-item")

    /// A dragged row or tile: the item for drops inside Boaz, and its page's address for Notes, Mail, Finder or
    /// another browser.
    struct Item: Transferable {
        let payload: String
        let url: URL?

        init(_ item: SidebarItem) {
            payload = SidebarDrag.payload(item)
            url = item.url
        }

        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: SidebarDrag.itemType) { Data($0.payload.utf8) }
            ProxyRepresentation { $0.url ?? URL(string: "about:blank")! }
                .exportingCondition { $0.url != nil }
            ProxyRepresentation { $0.url?.absoluteString ?? "" }
                .exportingCondition { $0.url != nil }
        }
    }

    /// Reads a drop's provider: Boaz's own item when it carries one, else its text (a link from another app).
    /// `loadTransferable` takes the first type the provider lists, which for a sidebar row is its address, so a
    /// dragged tab would open again as a link instead of moving.
    @MainActor
    static func load(_ provider: NSItemProvider, then drop: @escaping @MainActor (Drop) -> Void) {
        if provider.hasItemConformingToTypeIdentifier(itemType.identifier) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: itemType.identifier) { data, _ in
                guard let data else { return }
                let payload = String(decoding: data, as: UTF8.self)
                Task { @MainActor in drop(Drop(payload: payload)) }
            }
        } else {
            _ = provider.loadTransferable(type: Drop.self) { result in
                guard case .success(let loaded) = result else { return }
                Task { @MainActor in drop(loaded) }
            }
        }
    }

    /// What a sidebar drop reads: a dragged item first, else text (a link from another app).
    struct Drop: Transferable {
        let payload: String

        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(importedContentType: SidebarDrag.itemType) { Drop(payload: String(decoding: $0, as: UTF8.self)) }
            ProxyRepresentation { (text: String) in Drop(payload: text) }
        }
    }
}

/// The sidebar's type, spacing, fills and motion (docs/design.md).
enum SidebarStyle {
    static let rowHeight: CGFloat = 34
    /// The gap between rows, so each row's hover and selection fill stands apart.
    static let rowSpacing: CGFloat = 2
    /// Rows' text size; Settings › Theme › Sidebar Text Size picks 14, 15 or 17 (`sidebarTextSize`).
    static let defaultTextSize: CGFloat = 15
    static func rowFont(size: CGFloat = defaultTextSize, selected: Bool = false) -> Font {
        ChromeType(base: size).row(selected: selected)
    }
    static func sectionFont(size: CGFloat = defaultTextSize) -> Font { ChromeType(base: size).sectionHeader }
    static func titleFont(size: CGFloat = defaultTextSize) -> Font { ChromeType(base: size).spaceTitle }
    /// The label color at 12%: one flat fill for the selection, on every theme.
    static func selection(increasedContrast: Bool = false) -> Color { .primary.opacity(increasedContrast ? 0.24 : 0.12) }
    /// Half the selection.
    static let hover = Color.primary.opacity(0.06)
    /// The open tab's and the hover wash's corner.
    nonisolated static let selectionRadius: CGFloat = 12
    /// How far the open tab runs past its row to reach the page: the sidebar's 8 pt inner margin, the 6 pt resize
    /// handle, and 1 pt over the page card's edge.
    nonisolated static let pageReach: CGFloat = 15
    /// The one curve for hover, selection and list changes.
    static let motion = Motion.quick.animation
}

/// The Mac's type ramp (docs/design.md). The Mac has no Dynamic Type, so the sidebar text size the user picks in
/// Settings (14, 15 or 17 pt) is the base every chrome size derives from.
struct ChromeType {
    var base = SidebarStyle.defaultTextSize

    func row(selected: Bool = false) -> Font { .system(size: base, weight: selected ? .medium : .regular) }
    var sectionHeader: Font { .system(size: base - 3, weight: .semibold) }
    var spaceTitle: Font { .system(size: base + 1, weight: .semibold) }
    /// The sidebar's small symbols: plus, lock, link, ellipsis.
    var glyph: Font { .system(size: base - 3, weight: .semibold) }
    var commandField: Font { .system(size: commandFieldSize) }
    var commandFieldSize: CGFloat { base + 4 }
    var commandRow: Font { .system(size: base - 1) }
    var commandCaption: Font { .system(size: base - 4) }
    /// Never below 11 pt, the smallest a Mac label reads at.
    var libraryLabel: Font { .system(size: max(base - 4, 11), weight: .medium) }

    /// A size drawn for the default base, grown or shrunk with the user's choice.
    func scaled(_ size: CGFloat) -> CGFloat { size * base / SidebarStyle.defaultTextSize }
}

extension EnvironmentValues {
    @Entry var sidebarTextSize = SidebarStyle.defaultTextSize
}

struct SidebarView: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(Preferences.sidebarTextSizeKey) private var textSize = SidebarStyle.defaultTextSize
    @State private var swipe: CGFloat = 0
    @State private var tileDrag = TileDrag()

    /// The open tabs' site colors (a split's two, else the active tab's), read in this view's update.
    private var openTabColors: [String: SiteColor] {
        let ids = browser.split.map { [$0.leading, $0.trailing] } ?? browser.activeTabID.map { [$0] } ?? []
        return Dictionary(ids.compactMap { id in browser.siteEdges[id].map { (id, $0.left) } }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        // The space's own appearance (`SpaceStyle.colorScheme(of:)`), whatever the system's.
        let appPalette = browser.isIncognito ? nil : suitePaletteForPlainSpace(browser.currentSpace)
        let appearance = browser.isIncognito ? scheme : appPalette?.colorScheme ?? SpaceStyle.colorScheme(of: browser.currentSpace) ?? scheme
        let style = SpaceStyle(browser.currentSpace, scheme: browser.isIncognito ? .dark : appearance,
                               solid: reduceTransparency)
        VStack(alignment: .leading, spacing: 8) {
            SidebarTopBar()
            GeometryReader { proxy in
                HStack(spacing: 4) {
                    AddressPill()
                        .frame(minWidth: 56, maxWidth: .infinity)
                    ExtensionActionsBar(availableWidth: max(0, proxy.size.width - 104))
                }
                .frame(width: proxy.size.width, height: SidebarStyle.rowHeight)
            }
            .frame(height: SidebarStyle.rowHeight)
            if !browser.isIncognito { FavoritesGrid(tint: style.tint) }
            ZStack(alignment: .top) {
                if browser.isIncognito {
                    IncognitoColumn()
                } else if let space = browser.currentSpace {
                    SpaceColumn(space: space, tint: style.tint)
                        .id(space.id)
                        // A cross-fade with a nudge from the side the space lies on; Reduce Motion cuts.
                        .transition(reduceMotion ? .identity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: browser.spaceEdge == .trailing ? 14 : -14)),
                            removal: .opacity))
                }
            }
            .animation(reduceMotion ? nil : SidebarGlass.switchAnimation, value: browser.currentSpace?.id)
            .offset(x: swipe)
            .frame(maxHeight: .infinity, alignment: .top)
            // Clipped above and below, not on the right: the open tab runs out to the page.
            .clipped()
            .transformAnchorPreference(key: OpenTabAnchors.self, value: .bounds) { $0.list = $1 }
            SidebarBottomBar()
        }
        .coordinateSpace(.named(TileDrag.space))
        .overlay(alignment: .topLeading) { TileGhost(tint: style.tint) }
        .environment(tileDrag)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.root")
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        // The open tab's selection, flowing into the page when docked beside it (`ItemRow` marks where it is).
        .backgroundPreferenceValue(OpenTabAnchors.self) { [colors = openTabColors] in
            OpenTabIndicator(anchors: $0, colors: colors)
        }
        .environment(\.colorScheme, appearance)
        .environment(\.pageColorScheme, scheme)
        // Incognito's text is always white on its violet, whatever space it falls back to.
        .environment(\.glassBeadsOnDark, browser.isIncognito || (appPalette.map { $0.scheme == .dark } ?? style.lightInk))
        .environment(\.sidebarTextSize, textSize)
        // `.secondary` below is the second style: dimmer text and icons that still read at 4.5:1. Increase Contrast
        // takes the system's label color.
        .foregroundStyle(browser.isIncognito ? .white : appPalette?.ink(.text, contrast) ??
                         (contrast == .increased ? style.highContrastForeground : style.foreground),
                         browser.isIncognito ? Color(white: 0.78) : appPalette?.ink(.muted, contrast) ?? style.secondaryOnFills)
        .glassPanel(glassPanelShape, space: browser.currentSpace, incognito: browser.isIncognito)
        .background {
            HorizontalSwipeReader { dx in
                swipe = max(-90, min(90, dx * 0.4))
            } onEnded: { dx in
                withAnimation(SidebarStyle.motion) { swipe = 0 }
                if dx < -70 { browser.shiftSpace(by: 1) } else if dx > 70 { browser.shiftSpace(by: -1) }
            }
        }
        .modifier(LiveFolderPresentations())
    }
}

// MARK: Top

private struct SidebarTopBar: View {
    @Environment(BrowserState.self) private var browser
    @State private var fullScreen = false

    var body: some View {
        let page = browser.activePage
        let keys = browser.model.keyBindings
        // While the command bar is up, a middle click goes to it.
        let idle = browser.commandMode == nil
        // Reload's middle click opens this page again in a new tab, as Chrome's does.
        let duplicate: (() -> Void)? = idle ? browser.activeURL.map { url in
            { browser.openInNewTab(url, title: browser.activeTab?.title) }
        } : nil
        HStack(spacing: 2) {
            Spacer().frame(width: fullScreen ? 6 : 64) // traffic lights, hidden in full screen
            HoverIconButton(symbol: "sidebar.left", help: "Toggle Sidebar", hint: keys.hint("Toggle Sidebar", .toggleSidebar)) {
                browser.toggleSidebar()
            }
            Spacer()
            if let engine = browser.activeEnginePage, engine.kind == .chromium {
                #if BOAZ_CHROMIUM
                if let adapter = engine.adapter as? ChromiumEnginePageAdapter {
                    ChromiumHistoryButton(adapter: adapter, forward: false, hint: keys.hint("Back", .goBack),
                        onError: { browser.model.showToast($0) }).frame(width: 26, height: 26)
                        .onMiddleClick(idle && adapter.state.canGoBack ? { browser.openHistoryEntryInNewTab(adapter, offset: -1) } : nil)
                    ChromiumHistoryButton(adapter: adapter, forward: true, hint: keys.hint("Forward", .goForward),
                        onError: { browser.model.showToast($0) }).frame(width: 26, height: 26)
                        .onMiddleClick(idle && adapter.state.canGoForward ? { browser.openHistoryEntryInNewTab(adapter, offset: 1) } : nil)
                }
                #endif
                HoverIconButton(symbol: engine.state.isLoading ? "xmark" : "arrow.clockwise",
                    help: engine.state.isLoading ? "Stop" : "Reload", hint: keys.hint("Reload", .reload)) {
                    if engine.state.isLoading { browser.stopLoading() } else { browser.reload() }
                }
                .onMiddleClick(duplicate)
            } else {
            HistoryButton(symbol: "arrow.left", help: "Back", hint: keys.hint("Back", .goBack),
                          items: (page?.backForwardList.backList ?? []).reversed(), action: browser.goBack)
            HistoryButton(symbol: "arrow.right", help: "Forward", hint: keys.hint("Forward", .goForward),
                          items: page?.backForwardList.forwardList ?? [], action: browser.goForward)
            HoverIconButton(symbol: page?.isLoading == true ? "xmark" : "arrow.clockwise",
                            help: page?.isLoading == true ? "Stop" : "Reload", hint: keys.hint("Reload", .reload)) {
                if page?.isLoading == true { page?.stopLoading() } else { browser.reload() }
            }
            .onMiddleClick(duplicate)
            }
        }
        .frame(height: 40)
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
        // Level with the traffic lights, which sit in the floating sidebar's top corner.
        .padding(.top, -glassPanelInset)
        .onAppear { fullScreen = browser.window?.styleMask.contains(.fullScreen) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            if note.object as? NSWindow === browser.window { fullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            if note.object as? NSWindow === browser.window { fullScreen = false }
        }
    }
}

/// Back or forward: click to step once, hold for the page's history (as Safari does). Disabled with no history.
private struct HistoryButton: View {
    @Environment(\.sidebarTextSize) private var textSize
    @Environment(BrowserState.self) private var browser
    let symbol: String
    let help: String
    let hint: String
    let items: [WebPage.BackForwardList.Item]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(items) { item in
                Button(item.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.url.host() ?? item.url.absoluteString) {
                    _ = browser.activePage?.load(item)
                }
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: textSize - 3, weight: items.isEmpty ? .regular : .bold))
                .frame(width: 26, height: 26)
                .background(.primary.opacity(hovering && !items.isEmpty ? 0.12 : 0),
                            in: .rect(cornerRadius: Radius.icon, style: .continuous))
                .contentShape(Rectangle())
        } primaryAction: {
            action()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(items.isEmpty)
        .opacity(items.isEmpty ? 0.4 : 1)
        .help(hint)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
        .motion(.quick, value: hovering)
        .onMiddleClick(browser.commandMode == nil ? items.first.map { item in
            { browser.openInNewTab(item.url, title: item.title) }
        } : nil)
    }
}

/// Arc's URL field in the sidebar: shows the host, opens the command bar on the current tab (⌘L).
private struct AddressPill: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.sidebarTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false
    @State private var showsProgress = false

    /// A Chromium page is loading (the WebKit pane has its own glow along the page's top edge).
    private var loading: Bool {
        guard let engine = browser.activeEnginePage, engine.kind == .chromium else { return false }
        return engine.state.isLoading
    }

    var body: some View {
        let url = browser.activeURL
        let palette = browser.isIncognito ? nil : SuiteThemeStore.shared.activePalette
        return Button { browser.commandMode = browser.activeTab == nil ? .newTab : .currentTab } label: {
            HStack(spacing: 6) {
                if browser.activeIsSecure {
                    Image(systemName: "lock.fill").font(.system(size: ChromeType(base: textSize).scaled(10))).foregroundStyle(.secondary)
                } else if url == nil, let palette {
                    Image(systemName: "magnifyingglass").font(.system(size: ChromeType(base: textSize).scaled(11)))
                        .foregroundStyle(palette.ink(.accent, contrast))
                        .accessibilityHidden(true)
                }
                Text(url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "Search or enter address")
                    .font(SidebarStyle.rowFont(size: textSize))
                    .foregroundStyle(palette?.ink(url == nil ? .muted : .accent, contrast) ?? (url == nil ? .secondary : .primary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if hovering, url != nil {
                    Image(systemName: "link").font(.system(size: ChromeType(base: textSize).scaled(11))).foregroundStyle(.secondary)
                        .onTapGesture { browser.copyActiveURL() }
                        .help(browser.model.keyBindings.hint("Copy URL", .copyURL))
                } else if let shortcut = browser.model.keyBindings.shortcut(browser.activeTab == nil ? .newTab : .openLocation) {
                    // The pill opens the command bar: its shortcut, so the keyboard way is in view.
                    Text(shortcut.displayString)
                        .font(SidebarStyle.sectionFont(size: textSize))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12).frame(height: SidebarStyle.rowHeight)
            .background {
                if palette == nil { GlassBead(shape: Capsule(), raised: false).brightness(hovering ? 0.03 : 0) }
            }
            .modifier(SuiteChromeSurface(palette: palette, shape: Capsule()))
            .overlay(alignment: .bottom) {
                if showsProgress { PillProgress(palette: palette).padding(.horizontal, 10).transition(.opacity) }
            }
            .clipShape(Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsProgress ? "Loading" : "")
        .onHover { hovering = $0 }
        .animation(SidebarStyle.motion, value: hovering)
        // Loads that finish within 300 ms show nothing.
        .task(id: loading) {
            guard loading else { return withMotion(.quick) { showsProgress = false } }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            withMotion(.quick) { showsProgress = true }
        }
    }
}

/// Page loading, shown in the chrome: a short line sweeps along the address pill's bottom edge. Under Reduce Motion
/// the line stays still.
private struct PillProgress: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let palette: SuitePalette?

    var body: some View {
        let fill = palette.map { AnyShapeStyle($0.ink(.accent, contrast)) } ?? AnyShapeStyle(Theme.glow)
        return GeometryReader { proxy in
            let width = proxy.size.width
            if reduceMotion {
                Capsule().fill(fill).opacity(palette == nil ? 0.6 : 1)
            } else {
                TimelineView(.animation) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                    Capsule().fill(fill)
                        .frame(width: width * 0.35)
                        .offset(x: width * 1.35 * phase - width * 0.35)
                }
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

// MARK: Favorites

/// A favorite held by the pointer, as Team-board moves its tickets: a press that travels 4 pt lifts the tile, a copy
/// rides the pointer where it was gripped, tilted by the hand's sideways speed, and the tile's own cell closes. The
/// lane under the pointer (Favorites, the space's Pinned or its Today) opens a slot: in Favorites where the pointer
/// is, so the other tiles make room; in Pinned and Today at the top. On release the copy flies into the slot and
/// settles flat, and the tab takes its place. Over nothing, the slot is the tile's own cell again.
@MainActor @Observable private final class TileDrag {
    enum Lane: Equatable { case favorites(Int), pinned, today }
    static let space = "sidebar.tileDrag"
    /// Team-board's slot and flight curves.
    static let slotMotion = Animation.timingCurve(0.45, 0, 0.2, 1, duration: 0.3)
    static let flight = Animation.timingCurve(0.45, 0, 0.1, 1, duration: 0.32)

    struct Held {
        let tab: SidebarItem
        /// Its cell when it was lifted.
        let home: Int
        /// Where the pointer took it, from the tile's top left.
        let grip: CGSize
        let size: CGSize
    }

    private(set) var held: Held?
    /// The pointer, in the sidebar's space (`space`).
    private(set) var pointer: CGPoint = .zero
    private(set) var target: Lane?
    private(set) var flying = false
    /// The hand's sideways speed (pt a frame) and when it last moved, for the copy's tilt.
    private(set) var speed: CGFloat = 0
    private(set) var moved = Date.distantPast
    /// Where the open slot is, in the sidebar's space; the copy lands there.
    var slot: CGRect = .zero
    @ObservationIgnored var grid: CGRect = .zero
    @ObservationIgnored var pinned: CGRect = .zero
    @ObservationIgnored var today: CGRect = .zero
    /// The space's scrolling list, which Pinned and Today are cut to.
    @ObservationIgnored var list: CGRect = .zero
    /// Each favorite's tile, by tab id: where a press picks one up. The gesture lives on the grid, which stays while
    /// the held tile's cell closes; on the tile it would end with it.
    @ObservationIgnored var tiles: [String: CGRect] = [:]
    /// Favorites less the held one, for the grid's slots.
    @ObservationIgnored private var others = 0
    /// When the last one landed: the release that dropped it is no click.
    @ObservationIgnored private var dropped = Date.distantPast

    /// A click on a tile, unless it ends a drag.
    var acceptsClicks: Bool { held == nil && Date.now.timeIntervalSince(dropped) > 0.25 }

    /// Where the held tile would land now; its own cell while the pointer is over no lane.
    var lane: Lane? { held.map { target ?? .favorites($0.home) } }

    func lift(_ tab: SidebarItem, home: Int, of count: Int, frame: CGRect, at start: CGPoint) {
        guard held == nil else { return }
        held = Held(tab: tab, home: home, grip: CGSize(width: start.x - frame.minX, height: start.y - frame.minY),
                    size: frame.size)
        others = count - 1
        pointer = start
        moved = .now
        speed = 0
        Haptics.slotChanged.play()
    }

    func follow(_ point: CGPoint) {
        guard held != nil, !flying else { return }
        let now = Date.now
        let frames = max(now.timeIntervalSince(moved) * 60, 0.5)
        speed = speed * 0.6 + (point.x - pointer.x) / frames * 0.4
        pointer = point
        moved = now
        let lane = lane(at: point)
        if lane != target {
            withAnimation(Self.slotMotion) { target = lane }
            Haptics.slotChanged.play()
        }
    }

    /// The copy flies into the open slot; `land` then moves the tab there, in the same frame the copy goes away.
    func drop(reduceMotion: Bool, land: @escaping (SidebarItem, Lane) -> Void) {
        guard let held, let lane, !flying else { return }
        flying = true
        // A row is shorter than a tile: the copy lands on the row's leading end, centered on it.
        let origin = switch lane {
        case .favorites: slot.origin
        case .pinned, .today: CGPoint(x: slot.minX, y: slot.midY - held.size.height / 2)
        }
        dropped = .now
        let finish = { [self] in
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                land(held.tab, lane)
                self.held = nil
                target = nil
                flying = false
            }
            Haptics.dropAccepted.play()
        }
        if reduceMotion { return finish() }
        withAnimation(Self.flight) {
            pointer = CGPoint(x: origin.x + held.grip.width, y: origin.y + held.grip.height)
        } completion: { finish() }
    }

    /// The system ended the drag without a release, as a trackpad pinch can: the tile goes back to its cell.
    func cancel() {
        guard held != nil, !flying else { return }
        withAnimation(Self.slotMotion) {
            held = nil
            target = nil
        }
    }

    private func lane(at point: CGPoint) -> Lane? {
        if grid.insetBy(dx: -6, dy: -8).contains(point) { return .favorites(cell(at: point)) }
        if pinned.intersection(list).contains(point) { return .pinned }
        if today.intersection(list).contains(point) { return .today }
        return nil
    }

    /// The grid's cell under `point`, laid out for the favorites less the held one plus the open slot.
    private func cell(at point: CGPoint) -> Int {
        let count = others + 1
        let columns = FavoritesGrid.columns(for: count)
        let column = Int((point.x - grid.minX) / ((grid.width + FavoritesGrid.spacing) / CGFloat(columns)))
        let row = Int((point.y - grid.minY) / (FavoritesGrid.tileHeight + FavoritesGrid.spacing))
        return min(max(row, 0) * columns + min(max(column, 0), columns - 1), count - 1)
    }
}

/// The held favorite's copy, riding the pointer above the whole sidebar.
private struct TileGhost: View {
    @Environment(TileDrag.self) private var drag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color

    var body: some View {
        if let held = drag.held {
            TimelineView(.animation(paused: drag.flying || reduceMotion)) { context in
                let origin = CGPoint(x: drag.pointer.x - held.grip.width, y: drag.pointer.y - held.grip.height)
                // Solid, as a held card is: the rows it passes over don't show through.
                FavoriteFace(tab: held.tab, tint: tint, active: false)
                    .frame(width: held.size.width, height: held.size.height)
                    .background(Color(nsColor: .windowBackgroundColor),
                                in: RoundedRectangle(cornerRadius: Radius.tile + 4, style: .continuous))
                    .shadow(color: .black.opacity(drag.flying ? 0.12 : 0.28), radius: drag.flying ? 4 : 14, y: drag.flying ? 2 : 9)
                    .scaleEffect(drag.flying ? 1 : 1.06, anchor: UnitPoint(x: held.grip.width / held.size.width,
                                                                         y: held.grip.height / held.size.height))
                    .rotationEffect(.degrees(drag.flying ? 0 : tilt(at: context.date)))
                    .offset(x: origin.x, y: origin.y)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.identity)
        }
    }

    /// Eased toward the hand's sideways speed, which fades once the hand stops; a slight lean at rest.
    private func tilt(at date: Date) -> Double {
        guard !reduceMotion else { return 0 }
        let decay = pow(0.85, max(date.timeIntervalSince(drag.moved) * 60, 0))
        return Double(max(-3, min(3, 1.2 + drag.speed * decay * 0.35)))
    }
}

private struct FavoritesGrid: View {
    static let spacing: CGFloat = 8
    static let tileHeight: CGFloat = 44

    /// Up to four a row, with the rows as even as they can be: six are two rows of three, not four and two.
    static func columns(for count: Int) -> Int {
        let rows = (max(count, 1) + 3) / 4
        return max(3, (count + rows - 1) / rows)
    }

    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(TileDrag.self) private var drag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color
    /// A tab or link dragged in from elsewhere: the cell it would take.
    @State private var incoming: Int?
    /// True while the grid's drag gesture runs; it resets even when the system cancels the drag without `onEnded`.
    @GestureState private var dragging = false

    private enum Cell: Identifiable {
        case tile(SidebarItem), slot
        var id: String { if case .tile(let tab) = self { tab.id } else { "favorites.slot" } }
    }

    var body: some View {
        let favorites = model.favorites(profileID: browser.currentSpace?.profileID)
        let container = browser.currentSpace.flatMap { model.sidebar.favoritesContainer(profileID: $0.profileID) }
        let cells = cells(favorites)
        let over: Bool = incoming != nil || { if case .favorites = drag.lane { return true }; return false }()
        Group {
            if cells.isEmpty {
                // While its only favorite is held elsewhere, the grid keeps a tile's height to come back to.
                Color.clear.frame(height: drag.held == nil ? 6 : Self.tileHeight)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns(for: cells.count)),
                          spacing: Self.spacing) {
                    ForEach(Array(cells.enumerated()), id: \.element.id) { index, cell in
                        switch cell {
                        case .tile(let tab): FavoriteTile(tab: tab, tint: tint)
                        case .slot:
                            Color.clear.frame(height: Self.tileHeight)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.slot = $0 }
                        }
                    }
                }
            }
        }
        .background { LaneHighlight(tint: tint, on: over) }
        .animation(TileDrag.slotMotion, value: cells.map(\.id))
        .animation(TileDrag.slotMotion, value: over)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.grid = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(TileDrag.space))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    if drag.held == nil, drag.acceptsClicks,
                       let home = favorites.firstIndex(where: { drag.tiles[$0.id]?.contains(value.startLocation) == true }),
                       let frame = drag.tiles[favorites[home].id] {
                        drag.lift(favorites[home], home: home, of: favorites.count, frame: frame, at: value.startLocation)
                    }
                    drag.follow(value.location)
                }
                .onEnded { _ in
                    // The space at release: a switch during the flight must not send the tab elsewhere.
                    let space = browser.currentSpace
                    drag.drop(reduceMotion: reduceMotion) { tab, lane in land(tab, in: lane, of: space, model: model) }
                }
        )
        .onChange(of: dragging) { _, now in if !now { drag.cancel() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favorites")
        .onDrop(of: [SidebarDrag.itemType, .plainText, .url],
                delegate: IncomingFavorite(count: favorites.count, width: drag.grid.width, incoming: $incoming) { providers, cell in
                    guard let container else { return false }
                    let before = cell < favorites.count ? favorites[cell].id : nil
                    // A link becomes a tab in the space it was dropped in, even if the space changes while it loads.
                    let space = browser.spaceID
                    for provider in providers {
                        SidebarDrag.load(provider) { drop in
                            dropItems([drop], into: container.id, before: before, inSpace: space, model: model, browser: browser)
                        }
                    }
                    return !providers.isEmpty
                })
    }

    /// The favorites as they stand while something is held: the held tile's cell closed, and the slot open where it
    /// would land.
    private func cells(_ favorites: [SidebarItem]) -> [Cell] {
        if let held = drag.held, favorites.contains(where: { $0.id == held.tab.id }) {
            var cells = favorites.filter { $0.id != held.tab.id }.map(Cell.tile)
            if case .favorites(let index) = drag.lane { cells.insert(.slot, at: min(index, cells.count)) }
            return cells
        }
        var cells = favorites.map(Cell.tile)
        if let incoming { cells.insert(.slot, at: min(incoming, cells.count)) }
        return cells
    }
}

/// A tab or link dragged in from the sidebar's list or another app: the grid opens a slot under the pointer and the
/// drop lands there.
private struct IncomingFavorite: DropDelegate {
    let count: Int
    let width: CGFloat
    @Binding var incoming: Int?
    let perform: ([NSItemProvider], Int) -> Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [SidebarDrag.itemType, .plainText, .url]) }
    func dropEntered(info: DropInfo) { aim(info) }
    /// A sidebar tab moves; a link from another app is copied, so its source keeps it.
    func dropUpdated(info: DropInfo) -> DropProposal? {
        aim(info)
        return DropProposal(operation: info.hasItemsConforming(to: [SidebarDrag.itemType]) ? .move : .copy)
    }
    func dropExited(info: DropInfo) { withAnimation(TileDrag.slotMotion) { incoming = nil } }

    func performDrop(info: DropInfo) -> Bool {
        let cell = incoming ?? count
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { incoming = nil }
        let handled = perform(info.itemProviders(for: [SidebarDrag.itemType, .plainText, .url]), cell)
        if handled { Haptics.dropAccepted.play() }
        return handled
    }

    private func aim(_ info: DropInfo) {
        let cells = count + 1
        let columns = FavoritesGrid.columns(for: cells)
        let column = Int(info.location.x / ((width + FavoritesGrid.spacing) / CGFloat(columns)))
        let row = Int(info.location.y / (FavoritesGrid.tileHeight + FavoritesGrid.spacing))
        let cell = min(max(row, 0) * columns + min(max(column, 0), columns - 1), cells - 1)
        guard cell != incoming else { return }
        withAnimation(TileDrag.slotMotion) { incoming = cell }
        Haptics.slotChanged.play()
    }
}

/// A favorite's look: its site's monogram on a glass bead washed with the site's color; the open one is white.
private struct FavoriteFace: View {
    let tab: SidebarItem
    let tint: Color
    let active: Bool

    var body: some View {
        // The icon's own color, once its icon is known; a black, white or gray icon keeps the neutral fill.
        let color = Favicons.shared.resolved(for: tab.url)?.color
        let tile = RoundedRectangle(cornerRadius: Radius.tile + 4, style: .continuous)
        SiteMonogram(url: tab.url, tint: tint, size: 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                GlassBead(shape: tile, selected: active)
                    .overlay { if !active, let color { tile.fill(color.opacity(0.22)) } }
            }
    }
}

private struct FavoriteTile: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(TileDrag.self) private var drag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: SidebarItem
    let tint: Color
    @State private var hovering = false

    var body: some View {
        #if BOAZ_CHROMIUM
        ZStack(alignment: .topTrailing) {
            activationTile
            if let page = browser.cachedChromiumPage(for: tab.id) {
                ChromiumAudioButton(page: page).padding(2)
            }
        }
        .modifier(ChromiumTabPreview(tabID: tab.id, title: tab.title, url: tab.url, enabled: drag.held == nil))
        #else
        activationTile
        #endif
    }

    private var activationTile: some View {
        let active = browser.activeTabID == tab.id
        // Flat at rest; only hovering lifts a tile.
        return FavoriteFace(tab: tab, tint: tint, active: active)
            .frame(height: FavoritesGrid.tileHeight)
            .offset(y: hovering && drag.held == nil && !reduceMotion ? -1 : 0)
            .animation(SidebarStyle.motion, value: hovering)
            .animation(SidebarStyle.motion, value: active)
            // On release, not on press: a press may be picking the tile up.
            .sidebarPress { if drag.acceptsClicks { browser.activate(tab) } }
            .accessibilityLabel(tab.title ?? tab.url?.host() ?? "Favorite")
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityAction(named: "Remove") { browser.remove(tab) }
            .accessibilityAction(named: "Move Earlier") { reorder(by: -1) }
            .accessibilityAction(named: "Move Later") { reorder(by: 1) }
            .onHover { hovering = $0 }
            .help(tab.title ?? tab.url?.absoluteString ?? "")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.tiles[tab.id] = $0 }
            .contextMenu { TabMenu(tab: tab) }
    }

    /// VoiceOver's and Voice Control's way to move a favorite a cell at a time.
    private func reorder(by step: Int) {
        let favorites = model.favorites(profileID: tab.profileID)
        guard let index = favorites.firstIndex(where: { $0.id == tab.id }), let box = tab.parentID else { return }
        let target = index + step
        guard favorites.indices.contains(target) else { return }
        let before = step < 0 ? favorites[target].id : favorites.indices.contains(target + 1) ? favorites[target + 1].id : nil
        withAnimation(TileDrag.slotMotion) { model.move(tab.id, into: box, before: before) }
    }
}

/// The lane a held favorite is over: Team-board's highlight, a tinted well with a ring.
private struct LaneHighlight: View {
    let tint: Color
    let on: Bool
    /// How far the well reaches past what it holds; a lane under the space's clipped list keeps to its own height.
    var inset = EdgeInsets(top: -4, leading: -4, bottom: -4, trailing: -4)

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.tile + 6, style: .continuous)
            .fill(tint.opacity(on ? 0.14 : 0))
            .strokeBorder(tint.opacity(on ? 0.55 : 0), lineWidth: 1.5)
            .padding(inset)
            .animation(TileDrag.slotMotion, value: on)
            .allowsHitTesting(false)
    }
}

/// Where a held favorite lands at the top of Pinned or Today: a row's room, opened while it's over that lane.
private struct LaneSlot: View {
    @Environment(TileDrag.self) private var drag
    let lane: TileDrag.Lane

    var body: some View {
        if drag.lane == lane {
            Color.clear.frame(height: SidebarStyle.rowHeight)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.slot = $0 }
                .transition(.opacity)
        }
    }
}

/// Moves a dropped favorite into the lane it landed in: a cell of Favorites, or the top of the space's Pinned or Today.
@MainActor
private func land(_ tab: SidebarItem, in lane: TileDrag.Lane, of space: Space?, model: MacModel) {
    switch lane {
    case .favorites(let cell):
        let favorites = model.favorites(profileID: tab.profileID)
        guard let box = tab.parentID, favorites.firstIndex(where: { $0.id == tab.id }) != cell else { return }
        let others = favorites.filter { $0.id != tab.id }
        model.move(tab.id, into: box, before: cell < others.count ? others[cell].id : nil)
    case .pinned, .today:
        guard let space,
              let box = model.sidebar.container(lane == .pinned ? .pinned : .unpinned, in: space.id) else { return }
        let first = lane == .pinned ? model.pinnedItems(in: space).first
            : model.sidebar.today(in: space.id, onDevice: model.deviceID).first
        model.move(tab.id, into: box.id, before: first?.id)
    }
}

// MARK: Space column

private struct SpaceColumn: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(TileDrag.self) private var drag
    let space: Space
    let tint: Color
    // Unused directly; held only so a Live Folders toggle in Settings redraws this space right away.
    @AppStorage private var liveFoldersEnabled: Bool
    @State private var pinnedTargeted = false
    @State private var todayTargeted = false
    /// Rows continue below the visible list (a short window): the last one fades so the list reads as scrollable.
    @State private var moreBelow = false
    private static let laneInset = EdgeInsets(top: 0, leading: -4, bottom: 0, trailing: -4)

    init(space: Space, tint: Color) {
        self.space = space
        self.tint = tint
        _liveFoldersEnabled = AppStorage(wrappedValue: false, Preferences.liveFoldersEnabledKey(for: space.profileID))
    }

    var body: some View {
        let pinned = model.pinnedItems(in: space)
        let pinnedBox = model.sidebar.container(.pinned, in: space.id)
        let todayBox = model.sidebar.container(.unpinned, in: space.id)
        // This Mac's tabs and groups, and folders from before devices were recorded (Tidy Tabs, an Arc import). Tabs
        // opened on the iPhone, and another Mac's groups, stay there.
        let today = model.sidebar.today(in: space.id, onDevice: model.deviceID)
        ScrollView {
            VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                // Pinned and Today are the lanes a held favorite can land in (`TileDrag`).
                VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                    SpaceHeader(space: space)
                        .dropDestination(for: SidebarDrag.Drop.self) { payloads, _ in
                            guard let pinnedBox else { return false }
                            return dropItems(payloads, into: pinnedBox.id, before: pinned.first?.id, model: model, browser: browser)
                        } isTargeted: { pinnedTargeted = $0; if $0 { Haptics.slotChanged.play() } }
                        .overlay(alignment: .bottom) { if pinnedTargeted { InsertionLine(tint: tint) } }
                    LaneSlot(lane: .pinned)
                    ForEach(pinned) { ItemRow(item: $0, depth: 0, tint: tint) }
                }
                .background { LaneHighlight(tint: tint, on: drag.lane == .pinned, inset: Self.laneInset) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.pinned = $0 }

                VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                    // Clear shows while there's a tab to archive, not for empty groups alone.
                    TodayDivider(space: space,
                                 hasTabs: !model.sidebar.clearable(in: space.id, onDevice: model.deviceID).tabs.isEmpty)
                        .dropDestination(for: SidebarDrag.Drop.self) { payloads, _ in
                            guard let todayBox else { return false }
                            return dropItems(payloads, into: todayBox.id, before: today.first?.id, model: model, browser: browser)
                        } isTargeted: { todayTargeted = $0; if $0 { Haptics.slotChanged.play() } }
                        .overlay(alignment: .bottom) { if todayTargeted { InsertionLine(tint: tint) } }
                    NewTabRow()
                    LaneSlot(lane: .today)
                    ForEach(today) { ItemRow(item: $0, depth: 0, tint: tint) }
                    Color.clear
                        .frame(height: 80)
                        .contentShape(Rectangle())
                        .dropDestination(for: SidebarDrag.Drop.self) { payloads, _ in
                            guard let todayBox else { return false }
                            return dropItems(payloads, into: todayBox.id, before: nil, model: model, browser: browser)
                        }
                }
                .background { LaneHighlight(tint: tint, on: drag.lane == .today, inset: Self.laneInset) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.today = $0 }
            }
            .animation(SidebarStyle.motion, value: pinned.map(\.id) + today.map(\.id))
            .animation(TileDrag.slotMotion, value: drag.lane)
        }
        .scrollIndicators(.never)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileDrag.space)) } action: { drag.list = $0 }
        // The 80 pt drop area under the last row doesn't count as more.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 80
        } action: { _, more in
            moreBelow = more
        }
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
            }
        }
        // VoiceOver jumps straight to a pinned or a Today tab, as Safari's tab rotors do.
        .accessibilityRotor("Pinned") {
            ForEach(pinned) { AccessibilityRotorEntry($0.title ?? $0.url?.host() ?? "Folder", id: $0.id) }
        }
        .accessibilityRotor("Today") {
            ForEach(today) { item in
                AccessibilityRotorEntry(item.kind == .folder ? "\(item.title ?? Sidebar.newGroupTitle), group"
                                        : item.title ?? item.url?.host() ?? "New Tab", id: item.id)
            }
        }
    }
}

private struct SpaceHeader: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.sidebarTextSize) private var textSize
    @Environment(MacModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let space: Space
    @State private var hovering = false
    @State private var switching = false

    var body: some View {
        HStack(spacing: 8) {
            // As wide as a row's icon, so the title lines up with the titles below it.
            SpaceIcon(space: space, size: 15).frame(width: 18)
            Text(space.title).font(SidebarStyle.titleFont(size: textSize)).lineLimit(1)
                .onTapGesture(count: 2) { browser.spaceEditor = .init(spaceID: space.id) }
                .help("Double-click to customize")
                .accessibilityAddTraits(.isHeader)
            Button { switching.toggle() } label: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: ChromeType(base: textSize).scaled(9), weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Switch Space")
            .accessibilityLabel("Switch Space")
            .accessibilityIdentifier("sidebar.switchSpace")
            // UI tests read the tint the sidebar is drawing from here.
            .accessibilityValue(UITestMode.isActive ? SidebarTintProbe.value(SpaceStyle(space, scheme: scheme).tintRGBA) : "")
            .popover(isPresented: $switching, arrowEdge: .trailing) {
                SpaceSwitcher { switching = false }.environment(model).environment(browser)
            }
            .onChange(of: browser.spaceID) { switching = false }
            Spacer()
            Menu {
                SpaceMenu(space: space)
            } label: {
                Image(systemName: "ellipsis").font(ChromeType(base: textSize).glyph).frame(width: 24, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 8).frame(height: SidebarStyle.rowHeight)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(SidebarStyle.motion, value: hovering)
        .contextMenu { SpaceMenu(space: space) }
        // A container of its own, named for the space: alone, the title takes the whole row's frame.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(space.title)
        .accessibilityIdentifier("sidebar.spaceHeader")
    }
}

struct SpaceMenu: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    let space: Space

    var body: some View {
        Button("Customize Space…") { browser.spaceEditor = .init(spaceID: space.id) }
        Button("Rename Space…") { browser.rename = .init(target: .space(space), text: space.title) }
        Button("New Folder") { withAnimation { model.newFolder(in: space) } }
        Button("New Group") { browser.newGroup(in: space) }
        NewLiveFolderMenu(space: space)
        SpaceAIMenuItems(space: space)
        if model.sidebar.spaces.count > 1, let index = model.sidebar.spaces.firstIndex(where: { $0.id == space.id }) {
            Divider()
            Button("Move Up") { withAnimation { try? model.store?.moveSpace(space.id, to: index - 1) } }.disabled(index == 0)
            Button("Move Down") { withAnimation { try? model.store?.moveSpace(space.id, to: index + 1) } }
                .disabled(index == model.sidebar.spaces.count - 1)
        }
        Divider()
        Button("Archive Today's Tabs") { withAnimation { model.clearToday(in: space) } }
        Button("New Space…") { browser.newSpace() }
        if model.sidebar.spaces.count > 1 {
            Divider()
            Button("Delete Space…", role: .destructive) { browser.spaceToDelete = space }
        }
    }
}

private struct TodayDivider: View {
    @Environment(MacModel.self) private var model
    @Environment(\.sidebarTextSize) private var textSize
    let space: Space
    let hasTabs: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(.primary.opacity(0.15)).frame(height: 1)
            if hasTabs && hovering {
                Button {
                    withAnimation(SidebarStyle.motion) { model.clearToday(in: space) }
                } label: {
                    Label("Clear", systemImage: "arrow.down").font(SidebarStyle.sectionFont(size: textSize))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(SidebarStyle.motion) { hovering = inside } }
    }
}

private struct NewTabRow: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.sidebarTextSize) private var textSize
    @State private var hovering = false

    var body: some View {
        Button { browser.commandMode = .newTab } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(ChromeType(base: textSize).glyph).frame(width: 18)
                Text("New Tab").font(SidebarStyle.rowFont(size: textSize))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).frame(height: SidebarStyle.rowHeight)
            .background(hovering ? SidebarStyle.hover : .clear, in: .rect(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(browser.model.keyBindings.hint("New Tab", .newTab))
        .onHover { hovering = $0 }
        .animation(SidebarStyle.motion, value: hovering)
    }
}

private struct InsertionLine: View {
    let tint: Color
    var body: some View {
        Capsule().fill(tint).frame(height: 2).padding(.horizontal, 8)
    }
}

/// An expanded empty group's one dim row, a place to drop tabs. VoiceOver skips it: the group says it's empty.
private struct EmptyGroupRow: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.sidebarTextSize) private var textSize
    let group: SidebarItem
    let depth: Int
    let tint: Color
    @State private var targeted = false
    /// Lines the text up with a row's title: the icon column (18) and the gap after it (8).
    private static let titleInset: CGFloat = 18 + 8

    var body: some View {
        Text("Drag tabs here")
            .font(SidebarStyle.rowFont(size: textSize))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 8 + Self.titleInset + CGFloat(depth) * 14)
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowHeight, alignment: .leading)
            .overlay {
                if targeted { RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(tint, lineWidth: 2) }
            }
            .contentShape(Rectangle())
            .dropDestination(for: SidebarDrag.Drop.self) { payloads, _ in
                dropItems(payloads, into: group.id, before: nil, model: model, browser: browser)
            } isTargeted: { targeted = $0; if $0 { Haptics.slotChanged.play() } }
            .accessibilityHidden(true)
    }
}

// MARK: Rows

/// A pinned or Today row; folders expand in place. Drop on a tab inserts above it, on a folder moves inside.
struct ItemRow: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarTextSize) private var textSize
    @Environment(\.selectionMergesIntoPage) private var merges
    @Environment(\.pageColorScheme) private var pageScheme
    let item: SidebarItem
    let depth: Int
    let tint: Color
    @State private var hovering = false
    /// The selection is on its way to this row: its ink waits for it, then crossfades.
    @State private var awaitingSelection = false
    @State private var targeted = false
    @State private var choosingIcon = false

    /// This tab's status in its live folder, if it is one of a live folder's tabs.
    private var liveStatus: LiveFolderState.ItemStatus?? {
        guard item.kind == .tab, let parent = model.item(item.parentID), parent.liveSource != nil else { return nil }
        return .some(LiveFolderRefresher.shared.state(of: parent)?.items[item.id])
    }

    /// A folder in Today (`MacModel.isGroup`).
    private var isGroup: Bool { model.isGroup(item) }


    var body: some View {
        VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
            row
            if item.kind == .folder && item.isExpanded {
                let children = model.sidebar.children(of: item.id)
                ForEach(children) { ItemRow(item: $0, depth: depth + 1, tint: tint) }
                if isGroup && children.isEmpty { EmptyGroupRow(group: item, depth: depth + 1, tint: tint) }
            }
        }
    }

    /// "<name>, group, N tabs" for a group; the title otherwise.
    private var spokenTitle: String {
        guard isGroup else { return title }
        let count = model.sidebar.children(of: item.id).count { $0.kind == .tab }
        return count == 0 ? "\(title), group, empty" : String(inflecting: "\(title), group, ^[\(count) tab](inflect: true)")
    }

    private var row: some View {
        let activeID = browser.activeTabID
        // A collapsed group holding the active tab wears its selection.
        let active = item.kind == .tab ? (activeID == item.id || browser.split?.contains(item.id) == true)
            : isGroup && !item.isExpanded && activeID.flatMap(model.item)?.parentID == item.id
        // The tab whose site colors the row's selection: its own, or a collapsed group's open tab.
        let openTabID = item.kind == .tab ? item.id : activeID ?? item.id
        let inked = active && !awaitingSelection
        // A collapsed group's tab count; none for an empty one.
        let collapsedCount = isGroup && !item.isExpanded ? model.sidebar.children(of: item.id).count(where: { $0.kind == .tab }) : 0
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                leadingIcon
                Text(title).font(SidebarStyle.rowFont(size: textSize, selected: active)).lineLimit(1)
                Spacer(minLength: 0)
                if collapsedCount > 0 {
                    Text("\(collapsedCount)")
                        .font(SidebarStyle.sectionFont(size: textSize))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 4)
                }
            }
            // A draft's status glyph says so; on the open tab's fill its title stays opaque, as its ink was measured.
            .opacity(liveStatus??.isDraft == true && !active ? 0.55 : 1)
            .padding(.leading, 8 + CGFloat(depth) * 14)
            .frame(maxHeight: .infinity)
            .sidebarPress(onMouseDown: item.kind == .tab && browser.commandMode == nil, action: open)
            .accessibilityLabel(spokenTitle)
            .accessibilityValue(item.kind == .folder ? (item.isExpanded ? "Expanded" : "Collapsed")
                                : liveStatus.map { LivePullIcon.label($0) } ?? "")
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(isGroup ? "sidebar.group.\(title)" : item.kind == .folder ? "sidebar.folder.\(title)"
                                     : liveStatus.map { LivePullIcon.identifier($0) } ?? "")
            // The row's everyday actions in VoiceOver's Actions rotor, not only behind the context menu.
            .accessibilityActions {
                if item.kind == .tab {
                    let pinned = model.isPinned(item)
                    Button(pinned ? "Unload" : "Archive") { browser.close(item) }
                    if browser.canRemove(item) { Button("Remove") { browser.remove(item) } }
                    if !browser.isPrivate(item) {
                        Button(pinned && !model.isFavorite(item) ? "Unpin Tab" : "Pin Tab") { browser.togglePin(item) }
                        Button("Rename") { browser.rename = .init(target: .item(item), text: item.title ?? "") }
                    }
                    Button("Open in Split View") { browser.openInSplit(item) }
                } else if isGroup {
                    Button(item.isExpanded ? "Collapse" : "Expand") { withAnimation(SidebarStyle.motion) { model.toggleExpanded(item) } }
                    Button("Rename") { browser.rename = .init(target: .item(item), text: item.title ?? "") }
                    Button("Ungroup") { model.ungroup(item) }
                    Button("Archive Group") { withAnimation(SidebarStyle.motion) { model.archiveGroup(item) } }
                }
            }
            .help(liveStatus??.detail ?? "")
            if item.kind == .tab, browser.hasWandered(item) {
                HoverIconButton(symbol: "arrow.uturn.backward", help: "Back to Pinned Page", size: 20) {
                    browser.returnToPinnedPage(item)
                }
                .foregroundStyle(hovering || active ? .primary : .secondary)
                .transition(.opacity)
            }
            #if BOAZ_CHROMIUM
            if item.kind == .tab, let page = browser.cachedChromiumPage(for: item.id) {
                ChromiumAudioButton(page: page)
            }
            #endif
            if hovering, item.kind == .tab {
                let pinned = model.isPinned(item)
                HoverIconButton(symbol: pinned ? "minus" : "xmark", help: pinned ? "Unload" : "Archive",
                                hint: pinned ? "Unload" : model.keyBindings.hint("Archive", .closeTab), size: 20) {
                    browser.close(item)
                }
            }
        }
        .padding(.trailing, 4)
        .frame(height: SidebarStyle.rowHeight)
        // The open tab wears its site's color and flows into the page's card; floating over the page, it's a pill.
        // The sidebar draws it (`OpenTabIndicator`), so it can run past the list's edge and travel between rows.
        // Other rows stay flat, with a faint wash under the pointer.
        // The site's fill from the moment the row opens, before its ink arrives, so the ink never fades in from white.
        .selectedInk(inked, on: active ? SiteColor.openTab(browser.siteEdges[openTabID]?.left, merges: merges,
                                                          pageScheme: pageScheme) : .white)
        .anchorPreference(key: OpenTabAnchors.self, value: .bounds) {
            active ? OpenTabAnchors(tabs: [.init(id: item.id, tabID: openTabID, bounds: $0)]) : OpenTabAnchors()
        }
        .background {
            if hovering && !active {
                RoundedRectangle(cornerRadius: SidebarStyle.selectionRadius, style: .continuous).fill(SidebarStyle.hover)
            }
        }
        .onChange(of: active) { _, active in awaitingSelection = active && !reduceMotion }
        // As the selection arrives.
        .task(id: awaitingSelection) {
            guard awaitingSelection else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { awaitingSelection = false }
        }
        // Closes as the row's own button does: a Today tab goes to the Archive, a pinned one unloads, and one already
        // unloaded leaves Pinned.
        .onMiddleClick(item.kind == .tab && browser.commandMode == nil ? { browser.middleClick(item) } : nil)
        .overlay(alignment: item.kind == .folder ? .center : .top) {
            if targeted {
                if item.kind == .folder {
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(tint, lineWidth: 2)
                } else {
                    InsertionLine(tint: tint).offset(y: -1)
                }
            }
        }
        .contentShape(Rectangle())
        #if BOAZ_CHROMIUM
        .modifier(ChromiumTabPreview(tabID: item.id, title: item.title, url: item.url, enabled: item.kind == .tab))
        #endif
        .onHover { inside in withAnimation(SidebarStyle.motion) { hovering = inside } }
        .animation(SidebarStyle.motion, value: active)
        .draggable(SidebarDrag.Item(item)) {
            Label(title, systemImage: item.kind == .folder ? "folder" : "globe")
                .padding(6).background(.regularMaterial, in: .rect(cornerRadius: Radius.icon))
        }
        .dropDestination(for: SidebarDrag.Drop.self) { payloads, _ in
            if item.kind == .folder {
                if !item.isExpanded { model.toggleExpanded(item) }
                return dropItems(payloads, into: item.id, before: nil, model: model, browser: browser)
            }
            return dropItems(payloads, into: item.parentID ?? "", before: item.id, model: model, browser: browser)
        } isTargeted: { targeted = $0; if $0 { Haptics.slotChanged.play() } }
        // Spring-loaded, as in Finder: a dragged tab held over a closed folder opens it.
        .task(id: targeted) {
            guard targeted, item.kind == .folder, !item.isExpanded else { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, targeted, !item.isExpanded else { return }
            withAnimation(SidebarStyle.motion) { model.toggleExpanded(item) }
        }
        .contextMenu {
            if item.kind == .folder {
                FolderMenu(folder: item) { choosingIcon = true }
            } else {
                TabMenu(tab: item)
            }
        }
        .popover(isPresented: $choosingIcon, arrowEdge: .trailing) { FolderIconPicker(folder: item) }
    }

    private func open() {
        if item.kind == .folder {
            withAnimation(SidebarStyle.motion) { model.toggleExpanded(item) }
        } else if NSEvent.modifierFlags.contains(.shift) {
            browser.openInSplit(item)
        } else {
            browser.activate(item)
        }
    }

    @ViewBuilder private var leadingIcon: some View {
        if item.kind == .folder {
            FolderGlyph(folder: item)
                .frame(width: 18)
                .overlay(alignment: .leading) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: ChromeType(base: textSize).scaled(8), weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(item.isExpanded ? 90 : 0))
                        // Reduce Motion: the chevron turns without spinning.
                        .transaction { if reduceMotion { $0.animation = nil } }
                        .offset(x: -12)
                        .opacity(hovering ? 1 : 0)
                }
        } else if let status = liveStatus {
            LivePullIcon(status: status).frame(width: 18)
        } else {
            SiteMonogram(url: item.url, tint: tint, size: 18)
        }
    }

    private var title: String {
        if item.kind == .folder { return item.title ?? "Folder" }
        let live = browser.isPrivate(item) ? nil : item.title
        return live ?? item.url?.host() ?? "New Tab"
    }
}

/// "Always Open github.com in Work", or "Stop Opening…" when that is already the rule.
private struct SiteRuleMenuItem: View {
    @Environment(MacModel.self) private var model
    let host: String
    let space: Space

    var body: some View {
        if let rule = model.siteRoute(host: host), rule.spaceID == space.id {
            Button("Stop Opening \(host) in \(space.title)", systemImage: "arrow.uturn.left.square") { model.removeRoute(rule) }
        } else {
            Button("Always Open \(host) in \(space.title)", systemImage: "arrow.right.square") {
                guard model.addRoute(host: host, pathPrefix: nil, to: space) != nil else { return }
                model.showToast("\(host) now opens in \(space.title)")
            }
        }
    }
}

struct TabMenu: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    let tab: SidebarItem

    var body: some View {
        if browser.hasWandered(tab) {
            Button("Back to Pinned Page") { browser.returnToPinnedPage(tab) }
            Divider()
        }
        // New
        Button("New Tab Below", systemImage: "plus") { browser.newTabAnchor = tab; browser.commandMode = .newTab }
        Button("Open in Split View", systemImage: "rectangle.split.2x1") { browser.openInSplit(tab) }
        Divider()
        // Organise
        if let url = tab.url {
            Button("Duplicate", systemImage: "plus.square.on.square") { browser.openTab(url, title: tab.title) }
        }
        if !browser.isPrivate(tab), let space = model.space(tab.spaceID),
           model.container(of: tab)?.containerKind == .unpinned {
            // In Today it's a group: this Mac's only.
            Button("Add to New Group", systemImage: "folder.badge.plus") { browser.addToNewGroup(tab) }
            let groups = model.groups(in: space).filter { $0.id != tab.parentID }
            if !groups.isEmpty {
                Menu {
                    ForEach(groups) { group in
                        Button(group.title ?? Sidebar.newGroupTitle) { withMotion(.standard) { model.move(tab.id, into: group.id, before: nil) } }
                    }
                } label: { Label("Move to Group", systemImage: "folder") }
            }
            if model.group(of: tab) != nil {
                Button("Remove from Group", systemImage: "folder.badge.minus") { withMotion(.standard) { model.removeFromGroup(tab) } }
            }
        } else if !browser.isPrivate(tab) {
            Button("Add to New Folder", systemImage: "folder.badge.plus") {
                withAnimation {
                    if let folder = model.addToNewFolder(tab) {
                        browser.rename = .init(target: .item(folder), text: folder.title ?? "")
                    }
                }
            }
            let folders = model.sidebar.children(of: model.container(of: tab)?.id ?? "")
                .filter { $0.kind == .folder && $0.id != tab.parentID }
            if !folders.isEmpty {
                Menu {
                    ForEach(folders) { folder in
                        Button(folder.title ?? "Folder") { withAnimation { model.move(tab.id, into: folder.id, before: nil) } }
                    }
                } label: { Label("Move to Folder", systemImage: "folder") }
            }
        }
        // Move
        if !browser.isPrivate(tab) {
            Divider()
            Button("Move Tab to New Window", systemImage: "macwindow.badge.plus") { model.openInNewWindow(tab) }
            let otherSpaces = model.sidebar.spaces.filter { $0.id != tab.spaceID }
            if !model.isFavorite(tab), !otherSpaces.isEmpty {
                Menu {
                    ForEach(otherSpaces) { space in
                        Button(space.title) { withAnimation { model.move(tab, to: space) } }
                    }
                } label: { Label("Move to Space", systemImage: "square.grid.2x2") }
            }
            if !model.isFavorite(tab), let host = SiteRuleInput.host(of: tab.url), let space = model.space(tab.spaceID) {
                SiteRuleMenuItem(host: host, space: space)
            }
        }
        // Pin + mute
        if !browser.isPrivate(tab) || mutable {
            Divider()
            if !browser.isPrivate(tab) {
                Button(model.isPinned(tab) && !model.isFavorite(tab) ? "Unpin Tab" : "Pin Tab",
                       systemImage: model.isPinned(tab) && !model.isFavorite(tab) ? "pin.slash" : "pin") {
                    withAnimation { browser.togglePin(tab) }
                }
            }
            #if BOAZ_CHROMIUM
            if let page = browser.cachedChromiumPage(for: tab.id) {
                Button(page.state.isMuted ? "Unmute Tab" : "Mute Tab",
                       systemImage: page.state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                    do { try page.setAudioMuted(!page.state.isMuted) }
                    catch { model.showToast("Couldn't change this tab's audio.") }
                }
            }
            #endif
        }
        Divider()
        if !browser.isPrivate(tab) {
            if !model.isFavorite(tab) { Button("Add to Favorites", systemImage: "star") { withAnimation { model.addToFavorites(tab) } } }
            Button("Rename…", systemImage: "pencil") { browser.rename = .init(target: .item(tab), text: tab.title ?? "") }
        }
        Button("Copy URL", systemImage: "link") {
            guard let url = tab.url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        if !browser.isPrivate(tab), let url = tab.url {
            Menu {
                ForEach(model.otherDevices) { device in
                    Button(device.name, systemImage: device.symbolName) {
                        model.send(url, title: tab.title, in: tab.spaceID ?? browser.spaceID, to: device)
                    }
                }
                if model.otherDevices.isEmpty { Button("No Other Devices") {}.disabled(true) }
            } label: { Label("Send to Your Devices", systemImage: "laptopcomputer.and.iphone") }
        }
        TabAIMenuItems(tab: tab)
        Divider()
        // Close
        Button(model.isPinned(tab) ? "Unload Tab" : "Archive Tab",
               systemImage: model.isPinned(tab) ? "minus" : "xmark") { browser.close(tab) }
        if browser.canRemove(tab) {
            Button(model.isFavorite(tab) ? "Remove from Favorites" : "Remove from Pinned", systemImage: "xmark") {
                browser.remove(tab)
            }
        }
        if !model.isPinned(tab) {
            Button("Close Other Tabs", systemImage: "xmark.square") { browser.closeOthers(tab) }
            Button("Close Tabs Below", systemImage: "arrow.down.to.line") { browser.closeBelow(tab) }
        }
    }

    /// Whether this tab has a muteable Chromium page.
    private var mutable: Bool {
        #if BOAZ_CHROMIUM
        browser.cachedChromiumPage(for: tab.id) != nil
        #else
        false
        #endif
    }
}

private struct IncognitoColumn: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.sidebarTextSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SidebarStyle.rowSpacing) {
                HStack(spacing: 8) {
                    Image(systemName: "eyeglasses")
                    Text("Incognito").font(SidebarStyle.titleFont(size: textSize))
                }
                .padding(.horizontal, 8).frame(height: SidebarStyle.rowHeight)
                NewTabRow()
                ForEach(browser.incognitoTabs) { ItemRow(item: $0, depth: 0, tint: Theme.violet) }
            }
        }
        .scrollIndicators(.never)
    }
}

// MARK: Bottom bar

private struct SidebarBottomBar: View {
    @Environment(\.sidebarTextSize) private var textSize
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var browser = browser
        HStack(spacing: 4) {
            HoverIconButton(symbol: "tray.full", help: "Library", hint: model.keyBindings.hint("Library", .showArchive),
                            bounce: browser.downloadArrivals, tilt: browser.catchTilt) {
                browser.libraryPanelPresented = true
            }
            .overlay { DownloadRing(progress: browser.downloadProgress, held: !browser.downloadFlights.isEmpty) }
            .accessibilityValue(browser.downloadProgress.map(\.spoken) ?? "")
            .accessibilityIdentifier("sidebar.libraryButton")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DownloadFlight.space)) } action: {
                browser.libraryButtonFrame = $0
            }
            .onDisappear { browser.libraryButtonFrame = nil }
            .popover(isPresented: $browser.libraryPanelPresented, arrowEdge: .trailing) {
                LibraryPanel().environment(model).environment(browser)
            }
            Spacer(minLength: 4)
            if !browser.isIncognito {
                // Too many spaces for a narrow sidebar: narrower slots, then the current space alone (the chevron and a
                // sideways swipe still reach the others), so Library and New stay in. No scroll view: a sideways
                // scroll over the sidebar switches spaces.
                ViewThatFits(in: .horizontal) {
                    SpacePill()
                    SpacePill(slot: 22)
                    SpacePill(slot: 30, currentOnly: true)
                }
            }
            Spacer(minLength: 4)
            Menu {
                Button("New Space") { browser.newSpace() }
                if let space = browser.currentSpace {
                    Button("New Folder") { model.newFolder(in: space) }
                    Button("New Group") { browser.newGroup(in: space) }
                    NewLiveFolderMenu(space: space)
                }
                Divider()
                Button("New Incognito Window") { openWindow(id: "incognito") }
                Button("Import from Arc…") { browser.showImport = true }
            } label: {
                Image(systemName: "plus").font(ChromeType(base: textSize).glyph).frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("New")
            .accessibilityIdentifier("control.newSpaceMenu")
            .fixedSize()
        }
        .frame(height: SidebarStyle.rowHeight)
    }
}

/// Every space in one Liquid Glass pill. The other spaces' icons are gray; the current one's is in color, on a white
/// bead that slides to the space you pick.
private struct SpacePill: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The bead's slide: a soft spring that settles without a bounce.
    static let slide = Animation.spring(response: 0.38, dampingFraction: 0.86)

    /// A fixed slot width when crowded; nil, slots from 30 to 42 pt.
    var slot: CGFloat?
    var currentOnly = false

    var body: some View {
        HStack(spacing: slot == nil ? 2 : 0) {
            ForEach(model.sidebar.spaces.filter { !currentOnly || $0.id == browser.spaceID }) { space in
                SpaceDot(space: space, slot: slot)
            }
        }
        // The bead lies under every icon, so it slides behind the ones it passes, to the current space's slot.
        .backgroundPreferenceValue(SpaceSlots.self) { slots in
            GeometryReader { proxy in
                if let id = browser.spaceID, let slot = slots[id].map({ proxy[$0] }) {
                    GlassBead(shape: Capsule(), selected: true)
                        .frame(width: slot.width, height: slot.height)
                        .offset(x: slot.minX, y: slot.minY)
                }
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .animation(reduceMotion ? nil : Self.slide, value: browser.spaceID)
    }
}

/// Where each space's slot lies in the pill, for the bead to slide to.
private struct SpaceSlots: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [Space.ID: Anchor<CGRect>] = [:]

    nonisolated static func reduce(value: inout [Space.ID: Anchor<CGRect>], nextValue: () -> [Space.ID: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct SpaceDot: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var environment
    let space: Space
    let slot: CGFloat?
    @State private var hovering = false

    var body: some View {
        let selected = browser.spaceID == space.id
        Button { browser.switchSpace(to: space.id) } label: {
            Group {
                if space.icon != nil {
                    SpaceIcon(space: space, size: 15)
                } else {
                    Circle().frame(width: 7, height: 7)
                }
            }
            // In color only when current: a symbol takes the space's color, an emoji its own.
            .foregroundStyle(selected ? onBead : Color.secondary)
            .grayscale(selected ? 0 : 1)
            .opacity(selected ? 1 : hovering ? 0.85 : 0.55)
            .scaleEffect(selected ? 1.08 : 1)
            // Wider than tall: 7.5 pt above and below the icon, up to 13.5 pt each side, down to 7.5 when crowded.
            .frame(minWidth: slot ?? 30, maxWidth: slot ?? 42)
            .frame(height: 30)
            .background {
                if hovering && !selected { Capsule().fill(SidebarStyle.hover) }
            }
            .animation(SidebarStyle.motion, value: hovering)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: SpaceSlots.self, value: .bounds) { [space.id: $0] }
        .accessibilityLabel(space.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
        .glassTooltip(space.title, dismissOn: browser.spaceID)
        .contextMenu { SpaceMenu(space: space) }
    }

    /// The space's color, darkened as little as it takes to read at 3:1 on the white bead (a white theme color).
    private var onBead: Color {
        let white = Color.Resolved(red: 1, green: 1, blue: 1)
        return Color(Contrast.legible(SpaceStyle(space, scheme: .light).tint.resolve(in: environment), on: [white], minimum: 3))
    }
}

// MARK: Drop handling

/// Moves dragged sidebar items, or opens dropped links as tabs at the drop point.
@discardableResult
func dropItems(_ drops: [SidebarDrag.Drop], into parentID: String, before beforeID: String?,
               inSpace spaceID: String? = nil, model: MacModel, browser: BrowserState) -> Bool {
    guard !parentID.isEmpty, !browser.isIncognito else { return false }
    var handled = false
    withAnimation(SidebarStyle.motion) {
        for payload in drops.map(\.payload) {
            if let id = SidebarDrag.itemID(payload) {
                model.move(id, into: parentID, before: beforeID)
                handled = true
            } else if let url = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
                      url.scheme?.hasPrefix("http") == true,
                      let tab = model.newTab(url, in: spaceID ?? browser.spaceID) {
                model.move(tab.id, into: parentID, before: beforeID)
                handled = true
            }
        }
    }
    if handled { Haptics.dropAccepted.play() }
    return handled
}

// MARK: Middle click

extension View {
    /// A middle click (the wheel button) on this view. On a sidebar tab it closes the tab, as in Safari and Chrome;
    /// everywhere else it opens where the click leads in a new tab, as on a link. Nil passes the click through.
    func onMiddleClick(_ action: (() -> Void)?) -> some View {
        background { MiddleClickReader(action: action) }
    }
}

extension View {
    /// A sidebar row or tile's click. Not a `Button`: a button inside a `draggable` view claims the mouse-down, so
    /// drags started on it failed and a click that moved a pixel was lost. A tap gesture leaves the drag to `draggable`.
    /// `onMouseDown` acts as the button goes down, as Chrome and Arc switch tabs, instead of on release; the drag
    /// still starts from the same press.
    func sidebarPress(onMouseDown: Bool = false, action: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture { if !onMouseDown { action() } }
            .background { if onMouseDown { MouseDownReader(action: action) } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

/// Runs `action` on a plain left mouse-down inside this view, letting the event through so a drag can follow.
private struct MouseDownReader: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.action = context.environment.sidebarAcceptsClicks ? action : nil
    }

    final class ReaderView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                // Control-click is the context menu.
                guard let self, let action = self.action, event.window === self.window, event.clickCount == 1,
                      !event.modifierFlags.contains(.control), self.window?.attachedSheet == nil,
                      self.visibleRect.intersection(self.bounds).contains(self.convert(event.locationInWindow, from: nil))
                else { return event }
                action()
                return event
            }
        }
    }
}

/// Taken before the window handles the click, so it works the first time on a window in the background without
/// bringing it forward; other clicks, and middle clicks anywhere else (a link in the page), pass through.
struct MiddleClickReader: NSViewRepresentable {
    /// Nil while something covers the sidebar (the command bar), so the click goes to that.
    var action: (() -> Void)?

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) { view.action = action }

    final class ClickView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                guard let self, let action = self.action, event.buttonNumber == 2, event.window === self.window,
                      self.window?.attachedSheet == nil,
                      // Rows scrolled out of the sidebar are clipped out of `visibleRect`, which SwiftUI can report
                      // taller than the row itself, so it is cut to the row's bounds.
                      self.visibleRect.intersection(self.bounds).contains(self.convert(event.locationInWindow, from: nil))
                else { return event }
                action()
                return nil
            }
        }
    }
}

// MARK: Two-finger swipe

/// Reports horizontal two-finger trackpad swipes over this view (in finger direction: negative = left).
/// Vertical scrolling passes through untouched.
struct HorizontalSwipeReader: NSViewRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat) -> Void

    func makeNSView(context: Context) -> SwipeView {
        let view = SwipeView()
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }

    func updateNSView(_ view: SwipeView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
    }

    final class SwipeView: NSView {
        var onChanged: ((CGFloat) -> Void)?
        var onEnded: ((CGFloat) -> Void)?
        private var monitor: Any?
        private var tracking = false
        private var accumulated: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window else { return event }
            if !event.momentumPhase.isEmpty { return tracking ? nil : event }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            switch event.phase {
            case .began:
                tracking = false
                accumulated = 0
                return event
            case .changed:
                if !tracking {
                    guard inside, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5,
                          abs(event.scrollingDeltaX) > 1 else { return event }
                    tracking = true
                }
                accumulated += dx
                onChanged?(accumulated)
                return nil
            case .ended, .cancelled:
                guard tracking else { return event }
                tracking = false
                onEnded?(accumulated)
                accumulated = 0
                return nil
            default:
                return tracking ? nil : event
            }
        }
    }
}

#if BOAZ_CHROMIUM
private struct ChromiumAudioButton: View {
    @Environment(MacModel.self) private var model
    let page: ChromiumEnginePageAdapter

    var body: some View {
        if page.state.isAudible || page.state.isMuted {
            HoverIconButton(symbol: page.state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            help: page.state.isMuted ? "Unmute Tab" : "Mute Tab", size: 20) {
                do { try page.setAudioMuted(!page.state.isMuted) }
                catch { model.showToast("Couldn't change this tab's audio.") }
            }
            .disabled(page.state.lifecycle == .closed || page.state.lifecycle == .closing)
        }
    }
}
#endif
