import AppKit
import BoazKit
import SwiftUI

// MARK: Glass

/// The sidebar's glass: the window's one blur (`WindowBackdrop`) shows through, and the space's tint sits on top of
/// it, so a space switch re-tints the whole sidebar in one motion. Reduce Transparency makes it solid.
struct SidebarGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.self) private var environment
    let color: WindowTheme.RGBA
    /// What Reduce Transparency's solid sidebar starts from: the space's own background, which its text was
    /// measured against.
    let base: Color

    /// A space switch: the tint and the sidebar's rows move together, eased out. Reduce Motion cuts instead.
    static let switchAnimation = Animation.easeOut(duration: 0.28)

    var body: some View {
        let tint = SidebarTint(color: color)
        ZStack(alignment: .top) {
            if reduceTransparency {
                SidebarTint.solid(color: color, over: solidBase).color
            } else {
                GlassTint(tint)
                // The glass's lit top edge.
                Rectangle().fill(.white.opacity(SidebarTint.highlightOpacity)).frame(height: 1)
            }
        }
        .overlay(alignment: .trailing) {
            if contrast == .increased { Rectangle().fill(.primary.opacity(0.35)).frame(width: 1) }
        }
        .animation(reduceMotion ? nil : Self.switchAnimation, value: tint)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var solidBase: WindowTheme.RGBA {
        let base = base.resolve(in: environment)
        return WindowTheme.RGBA(red: Double(base.red), green: Double(base.green), blue: Double(base.blue))
    }

    /// Incognito has no spaces: its glass takes the incognito window's violet.
    static var incognitoColor: WindowTheme.RGBA {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let violet = Theme.violet.resolve(in: environment)
        return WindowTheme.RGBA(red: Double(violet.red), green: Double(violet.green), blue: Double(violet.blue))
    }
}

/// A `SidebarTint` drawn top to bottom. Animatable stop by stop, so a space switch moves the colors themselves.
struct GlassTint: View, Animatable {
    var vector: TintVector

    init(_ tint: SidebarTint) { vector = TintVector(tint) }

    // Nonisolated, so the `Animatable` conformance isn't isolated to the main actor (this module's default).
    nonisolated var animatableData: TintVector {
        get { vector }
        set { vector = newValue }
    }

    var body: some View {
        LinearGradient(stops: vector.gradientStops, startPoint: .top, endPoint: .bottom)
    }
}

/// A tint's stops as one vector: red, green, blue, alpha and location for each stop.
nonisolated struct TintVector: VectorArithmetic {
    var values: [Double]

    init(values: [Double]) { self.values = values }

    init(_ tint: SidebarTint) {
        values = tint.stops.flatMap { [$0.color.red, $0.color.green, $0.color.blue, $0.color.alpha, $0.location] }
    }

    var gradientStops: [Gradient.Stop] {
        stride(from: 0, to: values.count - 4, by: 5).map { i in
            Gradient.Stop(color: Color(.sRGB, red: values[i], green: values[i + 1], blue: values[i + 2],
                                       opacity: min(max(values[i + 3], 0), 1)),
                          location: values[i + 4])
        }
    }

    static var zero: TintVector { TintVector(values: []) }

    static func + (a: TintVector, b: TintVector) -> TintVector { combine(a, b, +) }
    static func - (a: TintVector, b: TintVector) -> TintVector { combine(a, b, -) }

    /// `zero` is empty: a missing component counts as 0.
    private static func combine(_ a: TintVector, _ b: TintVector, _ op: (Double, Double) -> Double) -> TintVector {
        let count = max(a.values.count, b.values.count)
        return TintVector(values: (0..<count).map { i in
            op(i < a.values.count ? a.values[i] : 0, i < b.values.count ? b.values[i] : 0)
        })
    }

    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}

// MARK: Context tab

/// The current space's name on the sidebar's outer edge, turned on its side, in the space's color. A click opens
/// the space switcher.
struct SpaceContextTab: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @State private var switching = false
    @State private var hovering = false
    /// The sidebar's width, when a drag on the tab should resize the sidebar as the edge under it does.
    var resizing: Binding<Double>?

    static let width: CGFloat = 14

    var body: some View {
        if !browser.isIncognito, let space = browser.currentSpace {
            let style = SpaceStyle(space, scheme: scheme)
            let tint = style.tint
            // The capsule is the space's color, a little deeper at the bottom; the name reads at 4.5:1 on both ends.
            let top = tint.resolve(in: environment)
            let bottom = Contrast.mix(top, Color.Resolved(red: 0, green: 0, blue: 0), 0.15)
            let text = Color(Contrast.legible(Color.Resolved(red: 1, green: 1, blue: 1), on: [top, bottom]))
            Button { switching.toggle() } label: {
                SidewaysLayout {
                    Text(space.title)
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.4)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .rotationEffect(.degrees(90))
                }
                .frame(width: Self.width)
                .frame(maxHeight: 132)
                .foregroundStyle(text)
                .background {
                    Capsule()
                        .fill(LinearGradient(colors: [Color(top), Color(bottom)], startPoint: .top, endPoint: .bottom))
                        .overlay(Capsule().strokeBorder(.white.opacity(SidebarTint.highlightOpacity), lineWidth: 0.5))
                        .shadow(color: .black.opacity(hovering ? 0.25 : 0.15), radius: hovering ? 5 : 3, y: 1)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(SidebarResizing(width: resizing, minimumDistance: 3))
            .onHover { hovering = $0 }
            .glassTooltip("Switch Space", edge: .trailing, dismissOn: browser.spaceID)
            .popover(isPresented: $switching, arrowEdge: .trailing) {
                SpaceSwitcher { switching = false }.environment(model).environment(browser)
            }
            .onChange(of: browser.spaceID) { switching = false }
            .motion(.quick, value: hovering)
            .animation(reduceMotion ? nil : SidebarGlass.switchAnimation, value: space.id)
            .accessibilityLabel("\(space.title) Space")
            .accessibilityHint("Shows every space to switch to")
            // UI tests read the tint the sidebar is drawing, as its top stop's color.
            .accessibilityValue(UITestMode.isActive ? Self.probe(style.tintRGBA) : "")
            .accessibilityIdentifier("sidebar.contextTab")
        }
    }
}

extension SpaceContextTab {
    static func probe(_ color: WindowTheme.RGBA) -> String {
        let top = SidebarTint(color: color).stops[0].color
        return String(format: "%.3f,%.3f,%.3f", top.red, top.green, top.blue)
    }
}

/// Lays out its one subview turned a quarter turn: the subview is measured lying down and the layout takes its
/// height as width and its width as height. The subview draws itself turned (`rotationEffect`).
private struct SidewaysLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: proposal.height, height: proposal.width))
        return CGSize(width: size.height, height: size.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = view.sizeThatFits(ProposedViewSize(width: bounds.height, height: bounds.width))
        view.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                   proposal: ProposedViewSize(width: size.width, height: size.height))
    }
}

// MARK: Space switcher

/// Every space, in a glass flyout tinted like the sidebar: click one to switch to it.
struct SpaceSwitcher: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Spaces")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.sidebar.spaces) { space in
                FlyoutRow(selected: space.id == browser.spaceID) {
                    dismiss()
                    browser.switchSpace(to: space.id)
                } label: {
                    SpaceIcon(space: space, size: 14).frame(width: 18)
                    Text(space.title).lineLimit(1)
                }
                .accessibilityLabel("\(space.title) Space")
            }
            Divider().padding(.vertical, 4)
            FlyoutRow(selected: false) {
                dismiss()
                browser.newSpace()
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 18)
                Text("New Space…")
            }
        }
        .padding(8)
        .frame(width: 232)
        .background { GlassTint(SidebarTint(color: SpaceStyle(browser.currentSpace, scheme: scheme).tintRGBA)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.spaceSwitcher")
    }
}

/// A row in a glass flyout: hover and selection fills as the sidebar's rows have.
private struct FlyoutRow<Label: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(selected ? SidebarStyle.selection() : hovering ? SidebarStyle.hover : .clear,
                        in: .rect(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motion(.quick, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A folder's tabs in a glass flyout, for the collapsed rail, where a folder can't open in place.
private struct FolderFlyout: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let folder: SidebarItem
    let dismiss: () -> Void

    var body: some View {
        let tabs = model.sidebar.children(of: folder.id).filter { $0.kind == .tab }
        let tint = SpaceStyle(browser.currentSpace, scheme: scheme)
        VStack(alignment: .leading, spacing: 2) {
            Text(folder.title ?? "Folder")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            if tabs.isEmpty {
                Text("No tabs").font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 8).frame(height: 30)
            }
            ForEach(tabs) { tab in
                FlyoutRow(selected: browser.activeTabID == tab.id) {
                    dismiss()
                    browser.activate(tab)
                } label: {
                    SiteMonogram(url: tab.url, tint: tint.tint, size: 16)
                    Text(tab.title ?? tab.url?.host() ?? "New Tab").lineLimit(1)
                }
            }
        }
        .padding(8)
        .frame(width: 248)
        .background { GlassTint(SidebarTint(color: tint.tintRGBA)) }
        .accessibilityElement(children: .contain)
    }
}

// MARK: Tooltips

extension View {
    /// A glass tooltip after 300 ms of hover, above the view or beside it. `dismissOn` hides it when that value
    /// changes (a space switch), so it never outlives what it described.
    func glassTooltip(_ text: String, edge: Edge = .top, dismissOn key: String? = nil) -> some View {
        modifier(GlassTooltip(text: text, edge: edge, key: key))
    }
}

private struct GlassTooltip: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    let edge: Edge
    let key: String?
    @State private var hovering = false
    @State private var showing = false
    /// A click (or the space changing) puts the tooltip away until the pointer leaves and comes back.
    @State private var dismissed = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                if !inside { dismissed = false }
            }
            .simultaneousGesture(TapGesture().onEnded { dismiss() })
            .task(id: hovering) {
                guard hovering else { return showing = false }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, !dismissed else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { showing = true }
            }
            .onChange(of: key) { dismiss() }
            .overlay(alignment: edge == .trailing ? .trailing : .top) {
                if showing {
                    Text(text)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(.white.opacity(SidebarTint.highlightOpacity), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                        .alignmentGuide(.top) { $0[.bottom] + 6 }
                        .alignmentGuide(.trailing) { $0[.leading] - 8 }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
    }

    private func dismiss() {
        dismissed = true
        showing = false
    }
}

/// Drag to resize the sidebar between 200 and 420 pt, rubber-banding past either end. No width, no gesture.
struct SidebarResizing: ViewModifier {
    let width: Binding<Double>?
    var minimumDistance: CGFloat = 1
    @State private var start: Double?

    func body(content: Content) -> some View {
        if let width {
            content.highPriorityGesture(DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
                .onChanged { value in
                    let origin = start ?? width.wrappedValue
                    start = origin
                    let current = width.wrappedValue
                    let next = rubberBand(origin + value.translation.width, in: 200...420, stretch: 24)
                    if (current - 200) * (next - 200) <= 0 || (current - 420) * (next - 420) <= 0, next != current {
                        Haptics.snap.play()
                    }
                    width.wrappedValue = next
                }
                .onEnded { _ in
                    start = nil
                    withMotion(.gesture(velocity: 0)) { width.wrappedValue = min(420, max(200, width.wrappedValue)) }
                })
        } else {
            content
        }
    }
}

// MARK: Auto-collapse

/// Settings › Theme › Sidebar. Expanded, the default, keeps the full sidebar; Auto-collapse folds it to a rail that
/// opens over the page while the pointer rests on it or the keyboard is in it.
enum SidebarLayout: String, CaseIterable, Identifiable {
    case expanded, autoCollapse
    var id: Self { self }
    var label: String {
        switch self {
        case .expanded: "Expanded"
        case .autoCollapse: "Auto-collapse"
        }
    }
}

/// The auto-collapsing sidebar: the rail in its own 72 pt column, opening over the page to the full sidebar. It
/// widens first and then shows the rows; closing, the rows go first and then it narrows.
struct AutoCollapseSidebar: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expandedWidth: Double
    @State private var hovering = false
    /// A click in the rail did what it asked: the rail stays closed until the pointer leaves and comes back.
    @State private var acted = false
    @State private var expanded = false
    @State private var showsFull = false

    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.86)

    /// The Library (Downloads…, the bottom bar's button) lives in the full sidebar, so asking for it opens it.
    private var wantsOpen: Bool { (hovering && !acted) || browser.libraryPanelPresented }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SidebarRail { if hovering { acted = true } }
                .opacity(showsFull ? 0 : 1)
                .allowsHitTesting(!showsFull)
                .accessibilityHidden(showsFull)
            if expanded {
                SidebarView()
                    .frame(width: expandedWidth)
                    .opacity(showsFull ? 1 : 0)
                    .allowsHitTesting(showsFull)
            }
        }
        .frame(width: expanded ? expandedWidth : SidebarRail.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        // Open, the sidebar lies over the page: the page blurs through it as the desktop does through the window.
        .background { if expanded { WindowBackdrop(blending: .withinWindow) } }
        .clipped()
        .shadow(color: .black.opacity(expanded ? 0.22 : 0), radius: 18, x: 4)
        // Open, the space's name rides the open sidebar's edge; the rail itself already shows every space.
        .overlay(alignment: .trailing) {
            if showsFull { SpaceContextTab().offset(x: SpaceContextTab.width / 2).transition(.opacity) }
        }
        .onHover { inside in
            hovering = inside
            if !inside { acted = false }
        }
        .onExitCommand { if hovering { acted = true } }
        .task(id: wantsOpen) { await move(open: wantsOpen) }
    }

    private func move(open: Bool) async {
        if open {
            // A pointer crossing the rail on its way elsewhere doesn't open it.
            if !browser.libraryPanelPresented { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            if reduceMotion { return set(expanded: true, full: true) }
            withAnimation(Self.spring) { expanded = true }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { showsFull = true }
        } else {
            guard expanded else { return }
            try? await Task.sleep(for: .milliseconds(200))
            // A popover, menu or drag that started in the open sidebar keeps it open until it ends.
            while !Task.isCancelled, holdsOpen { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            if reduceMotion { return set(expanded: false, full: false) }
            withAnimation(.easeOut(duration: 0.1)) { showsFull = false }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            withAnimation(Self.spring) { expanded = false }
        }
    }

    private func set(expanded: Bool, full: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.expanded = expanded
            showsFull = full
        }
    }

    private var holdsOpen: Bool {
        NSEvent.pressedMouseButtons != 0
            || RunLoop.main.currentMode == .eventTracking
            || browser.window?.attachedSheet != nil
            || NSApp.windows.contains { popover in
                popover.isVisible && String(describing: type(of: popover)).contains("Popover")
                    && (popover.parent === browser.window || popover.parent == nil && browser.window?.isKeyWindow == true)
            }
    }
}

/// The collapsed sidebar: every space's icon (the current one raised in its color), the current space's pinned
/// tabs and folders, and New Tab.
struct SidebarRail: View {
    static let width: CGFloat = 72

    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let acted: () -> Void

    var body: some View {
        let appearance = SpaceStyle.colorScheme(of: browser.currentSpace) ?? scheme
        let style = SpaceStyle(browser.currentSpace, scheme: appearance, glass: true)
        let pinned = browser.currentSpace.map { model.pinnedItems(in: $0) } ?? []
        VStack(spacing: 6) {
            // The traffic lights' corner, and a place to drag the window by.
            Color.clear.frame(height: 40).contentShape(Rectangle()).gesture(WindowDragGesture())
            ForEach(model.sidebar.spaces) { space in
                RailButton(selected: space.id == browser.spaceID, tint: SpaceStyle(space, scheme: appearance).tint) {
                    acted()
                    browser.switchSpace(to: space.id)
                } label: {
                    if space.icon != nil { SpaceIcon(space: space, size: 16) } else { Circle().frame(width: 7, height: 7) }
                }
                .accessibilityLabel("\(space.title) Space")
                .contextMenu { SpaceMenu(space: space) }
            }
            Capsule().fill(.primary.opacity(0.15)).frame(width: 24, height: 1).padding(.vertical, 4)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(pinned) { item in
                        RailItem(item: item, tint: style.tint, acted: acted)
                    }
                    if pinned.isEmpty {
                        Text("No pins").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
                    }
                }
            }
            .scrollIndicators(.never)
            RailButton(selected: false, tint: style.tint) {
                acted()
                browser.commandMode = .newTab
            } label: {
                Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
            }
            .accessibilityLabel("New Tab")
        }
        .padding(.bottom, 8)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, appearance)
        .foregroundStyle(style.foreground, style.secondaryOnFills)
        .background { SidebarGlass(color: style.tintRGBA, base: style.background) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar, collapsed")
        .accessibilityIdentifier("sidebar.rail")
    }
}

/// A rail tab, or a folder that opens its tabs in a flyout.
private struct RailItem: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    let item: SidebarItem
    let tint: Color
    let acted: () -> Void
    @State private var showsFolder = false

    var body: some View {
        RailButton(selected: browser.activeTabID == item.id, tint: tint) {
            acted()
            if item.kind == .folder { showsFolder.toggle() } else { browser.activate(item) }
        } label: {
            if item.kind == .folder {
                FolderGlyph(folder: item)
            } else {
                SiteMonogram(url: item.url, tint: tint, size: 20)
            }
        }
        .accessibilityLabel(item.kind == .folder ? "\(item.title ?? "Folder"), folder" : item.title ?? item.url?.host() ?? "Tab")
        .popover(isPresented: $showsFolder, arrowEdge: .trailing) {
            FolderFlyout(folder: item) { showsFolder = false }.environment(model).environment(browser)
        }
        .onChange(of: browser.spaceID) { showsFolder = false }
        .contextMenu { if item.kind == .tab { TabMenu(tab: item) } }
    }
}

/// A 36 pt rail button; selected, it's raised and filled with the space's color.
private struct RailButton<Label: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(width: 36, height: 36)
                .background {
                    RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                        .fill(selected ? AnyShapeStyle(tint.opacity(0.35)) : AnyShapeStyle(hovering ? SidebarStyle.hover : .clear))
                        .shadow(color: .black.opacity(selected ? 0.2 : 0), radius: 4, y: 2)
                }
                .offset(y: selected && !reduceMotion ? -1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motion(.quick, value: hovering)
        .motion(.quick, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
