import AppKit
import BoazKit
import SwiftUI

// MARK: Glass

/// The sidebar's glass: the window's one blur (`WindowBackdrop`) shows through, and the space's tint sits on top of
/// it, so a space switch re-tints the whole sidebar in one motion. Reduce Transparency makes it solid.
struct SidebarGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            }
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

// MARK: Glass panel and beads

/// The sidebar's shape: a card floating `glassPanelInset` in from the window's edges, its corners concentric with the
/// window's, as the page's card is.
let glassPanelShape = ConcentricRectangle(corners: .concentric(minimum: .fixed(Radius.tile)), isUniform: true)
/// 6 pt, not the page card's 8: at 8 the card's corner curve runs through the traffic lights, which macOS places.
let glassPanelInset: CGFloat = 6

extension View {
    /// A floating glass card: frost over what's behind it, the space's tint, a soft inner glow of the tint, a rim lit
    /// from the top and a deep shadow. The glass is in the lighting, as in the codexrui reference: the shadow lifts
    /// the card off the window, and the rim and glow give it an edge and a body.
    func glassPanel<S: Shape>(_ shape: S, color: WindowTheme.RGBA, base: Color) -> some View {
        modifier(GlassPanel(shape: shape, color: color, base: base))
    }

    /// Rows drawn on the selection: ink for its fill, a white pill's (light) unless it takes the page's color.
    func selectedInk(_ selected: Bool, scheme: ColorScheme = .light) -> some View {
        modifier(SelectedInk(selected: selected, scheme: scheme))
    }
}

extension EnvironmentValues {
    /// A view that would float in its own glass card is inside one already (the auto-collapsing sidebar's).
    @Entry var insideGlassPanel = false
    /// The open tab flows into the page's card beside it: true for the docked sidebar. Floating over the page (the
    /// rail's or the peek's), it's a white pill.
    @Entry var selectionMergesIntoPage = false
    /// The appearance the page's card is drawn in, which a merging selection takes with its color.
    @Entry var pageColorScheme: ColorScheme = .light
    /// The sidebar's text is light (`SpaceStyle.lightInk`), so an unselected glass bead takes the dark sheen under it.
    @Entry var glassBeadsOnDark = false
    /// False while the sidebar is mounted but not shown (the auto-collapse sidebar opening or closing), so a click
    /// can't reach a row nobody sees.
    @Entry var sidebarAcceptsClicks = true
}

/// The open tab when it flows into the page: rounded on the left, running `reach` past its row to overlap the page
/// card's edge, with concave fillets above and below where it meets it, so tab and page read as one surface.
nonisolated struct MergingTabShape: Shape {
    var radius: CGFloat
    var reach: CGFloat
    var flare: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2), right = rect.maxX + reach, f = flare
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: right - f, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: right, y: rect.minY), tangent2End: CGPoint(x: right, y: rect.minY - f), radius: f)
        path.addLine(to: CGPoint(x: right, y: rect.maxY + f))
        path.addArc(tangent1End: CGPoint(x: right, y: rect.maxY), tangent2End: CGPoint(x: right - f, y: rect.maxY), radius: f)
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r), radius: r)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(tangent1End: rect.origin, tangent2End: CGPoint(x: rect.minX + r, y: rect.minY), radius: r)
        path.closeSubpath()
        return path
    }
}

/// Where the open tabs (two in a split) and the tab list lie, for the sidebar to draw the merging tabs: the list's
/// scroll view clips what's in it, so the tabs that run out to the page are drawn by the sidebar, over the list.
struct OpenTabAnchors: PreferenceKey {
    nonisolated(unsafe) static var defaultValue = OpenTabAnchors()
    var tabs: [Anchor<CGRect>] = []
    var list: Anchor<CGRect>?

    nonisolated static func reduce(value: inout OpenTabAnchors, nextValue: () -> OpenTabAnchors) {
        let next = nextValue()
        value.tabs += next.tabs
        value.list = value.list ?? next.list
    }
}

/// The open tabs in the page's color, each flowing into the page, cut off where the tab list ends above and below.
struct OpenTabMerge: View {
    @Environment(\.pageColorScheme) private var pageScheme
    let anchors: OpenTabAnchors

    var body: some View {
        GeometryReader { proxy in
            OpenTabMergeShape(tabs: anchors.tabs.map { proxy[$0] }, list: anchors.list.map { proxy[$0] })
                .fill(Color(nsColor: .textBackgroundColor))
                .environment(\.colorScheme, pageScheme)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private nonisolated struct OpenTabMergeShape: Shape {
    let tabs: [CGRect]
    let list: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for tab in tabs {
            path.addPath(MergingTabShape(radius: SidebarStyle.selectionRadius, reach: SidebarStyle.pageReach, flare: 12).path(in: tab))
        }
        guard let list, !tabs.isEmpty else { return path }
        return path.intersection(Path(CGRect(x: list.minX - 1, y: list.minY, width: list.width + SidebarStyle.pageReach + 2,
                                             height: list.height)))
    }
}

private struct GlassPanel<S: Shape>: ViewModifier {
    @Environment(\.insideGlassPanel) private var inside
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let color: WindowTheme.RGBA
    let base: Color

    @ViewBuilder func body(content: Content) -> some View {
        if inside { content } else { card(content) }
    }

    private func card(_ content: Content) -> some View {
        let dark = scheme == .dark
        return content
            .background {
                ZStack {
                    if !reduceTransparency {
                        Rectangle().fill(.ultraThinMaterial)
                        // A little lighter than the window around it, so the card stands off the space's color.
                        Color.white.opacity(dark ? 0.04 : 0.18)
                    }
                    SidebarGlass(color: color, base: base)
                    if !reduceTransparency {
                        shape.stroke(color.color.opacity(dark ? 0.4 : 0.3), lineWidth: 28).blur(radius: 22)
                    }
                    // The rim, under the rows: the open tab passes over it on its way to the page.
                    shape.stroke(LinearGradient(colors: [.white.opacity(dark ? 0.34 : 0.85), .white.opacity(dark ? 0.06 : 0.3),
                                                         .white.opacity(dark ? 0.1 : 0.4)],
                                                startPoint: .top, endPoint: .bottom),
                                 lineWidth: 2)
                    if contrast == .increased { shape.stroke(.primary.opacity(0.5), lineWidth: 2) }
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(dark ? 0.55 : 0.2), radius: 28, y: 18)
                .shadow(color: .black.opacity(dark ? 0.35 : 0.1), radius: 8, y: 4)
            }
            // Floating in from the window's edges.
            .padding(.leading, glassPanelInset)
            .padding(.vertical, glassPanelInset)
    }
}

/// A glass bead or pill, as the reference's buttons: a white sheen from top to bottom, a rim lit from the top and a
/// small shadow under it. Selected, it's solid white, the one bright thing in the sidebar.
struct GlassBead<S: Shape>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.glassBeadsOnDark) private var onDark
    let shape: S
    var selected = false
    var raised = true

    var body: some View {
        let dark = scheme == .dark || onDark
        let sheen: [Color] = selected ? [.white, Color(white: 0.96)]
            : dark ? [.white.opacity(0.16), .white.opacity(0.045)] : [.white.opacity(0.62), .white.opacity(0.3)]
        shape.fill(LinearGradient(colors: sheen, startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.stroke(LinearGradient(colors: [.white.opacity(dark && !selected ? 0.28 : 0.95),
                                                     .white.opacity(dark && !selected ? 0.05 : 0.25)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .overlay { if !dark || selected { shape.stroke(.black.opacity(selected ? 0.06 : 0.05), lineWidth: 0.5) } }
            .shadow(color: .black.opacity(raised ? (selected ? (dark ? 0.45 : 0.16) : (dark ? 0.4 : 0.08)) : 0),
                    radius: selected ? 8 : 5, y: selected ? 5 : 3)
    }
}

private struct SelectedInk: ViewModifier {
    let selected: Bool
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        if selected {
            content
                .environment(\.colorScheme, scheme)
                .foregroundStyle(scheme == .dark ? Color(white: 0.95) : Color(white: 0.1),
                                 scheme == .dark ? Color(white: 0.68) : Color(white: 0.36))
        } else {
            content
        }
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

// MARK: Tint probe

enum SidebarTintProbe {
    /// What UI tests read to see the tint the sidebar is drawing: its top stop's color.
    static func value(_ color: WindowTheme.RGBA) -> String {
        let top = SidebarTint(color: color).stops[0].color
        return String(format: "%.3f,%.3f,%.3f", top.red, top.green, top.blue)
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
        let tabs = tabs(in: folder.id)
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

    /// The folder's tabs, and those of the folders inside it (an imported bookmark folder can nest), in order.
    private func tabs(in folderID: SidebarItem.ID) -> [SidebarItem] {
        model.sidebar.children(of: folderID).flatMap { item in
            item.kind == .tab ? [item] : item.kind == .folder ? tabs(in: item.id) : []
        }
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

/// The auto-collapsing sidebar: the rail in its own 80 pt column, opening over the page to the full sidebar. It
/// widens first and then shows the rows; closing, the rows go first and then it narrows.
struct AutoCollapseSidebar: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expandedWidth: Double
    @State private var hovering = false
    /// A click in the rail did what it asked: the rail stays closed until the pointer leaves and comes back.
    @State private var acted = false
    @State private var expanded = false
    @State private var showsFull = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.86)

    /// The Library (Downloads…, the bottom bar's button) lives in the full sidebar, so asking for it opens it.
    private var wantsOpen: Bool { (hovering && !acted) || browser.libraryPanelPresented }

    var body: some View {
        let appearance = SpaceStyle.colorScheme(of: browser.currentSpace) ?? scheme
        let style = SpaceStyle(browser.currentSpace, scheme: appearance, glass: true, solid: reduceTransparency)
        ZStack(alignment: .topLeading) {
            SidebarRail { if hovering { acted = true } }
                .opacity(showsFull ? 0 : 1)
                .allowsHitTesting(!showsFull)
                .accessibilityHidden(showsFull)
            if expanded {
                SidebarView()
                    .frame(width: expandedWidth - glassPanelInset)
                    .opacity(showsFull ? 1 : 0)
                    .allowsHitTesting(showsFull)
                    .environment(\.sidebarAcceptsClicks, showsFull)
            }
        }
        .environment(\.insideGlassPanel, true)
        // One glass card for the rail and the sidebar it opens to: the card widens, then the rows show.
        .frame(width: expanded ? expandedWidth - glassPanelInset : SidebarRail.width - 2 * glassPanelInset, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(glassPanelShape)
        .glassPanel(glassPanelShape, color: style.tintRGBA, base: style.background)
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
    /// The rail's column: a card wide enough for the traffic lights in its top corner, and its 6 pt gaps.
    static let width: CGFloat = 80

    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let acted: () -> Void

    var body: some View {
        let appearance = SpaceStyle.colorScheme(of: browser.currentSpace) ?? scheme
        let style = SpaceStyle(browser.currentSpace, scheme: appearance, glass: true, solid: reduceTransparency)
        let pinned = browser.currentSpace.map { model.pinnedItems(in: $0) } ?? []
        VStack(spacing: 6) {
            // The traffic lights' corner, and a place to drag the window by.
            Color.clear.frame(height: 32).contentShape(Rectangle()).gesture(WindowDragGesture())
            // Spaces and pins scroll together, so however many spaces there are, New Tab stays below them.
            ScrollView {
                VStack(spacing: 6) {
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
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                Capsule().fill(.primary.opacity(0.15)).frame(width: 24, height: 1).padding(.vertical, 6)
                VStack(spacing: 4) {
                    ForEach(pinned) { item in
                        RailItem(item: item, tint: style.tint, acted: acted)
                    }
                    if pinned.isEmpty {
                        Text("No pins").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
                    }
                }
                // The scroll view's full width and a margin, so it doesn't clip the beads' shadows.
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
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
        .frame(width: Self.width - 2 * glassPanelInset)
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, appearance)
        .environment(\.glassBeadsOnDark, style.lightInk)
        .foregroundStyle(style.foreground, style.secondaryOnFills)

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

/// A 40 pt glass bead; selected, it's white.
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
                .selectedInk(selected)
                .frame(width: 40, height: 40)
                .background { GlassBead(shape: Circle(), selected: selected).opacity(selected || hovering ? 1 : 0.8) }
                .offset(y: hovering && !reduceMotion ? -1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motion(.quick, value: hovering)
        .motion(.quick, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
