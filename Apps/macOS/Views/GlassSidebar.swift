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
    func glassPanel<S: Shape>(_ shape: S, space: Space?, incognito: Bool = false) -> some View {
        modifier(GlassPanel(shape: shape, space: space, incognito: incognito))
    }

    /// Rows drawn on the selection: ink chosen against its fill (a white pill's unless it wears a site's color), at
    /// 4.5:1 or more.
    func selectedInk(_ selected: Bool, on fill: SiteColor = .white) -> some View {
        modifier(SelectedInkFade(selected: selected, fill: fill))
    }
}

extension EnvironmentValues {
    /// A view that would float in its own glass card is inside one already (the auto-collapsing sidebar's).
    @Entry var insideGlassPanel = false
    /// The open tab flows into the page's card beside it: true for the docked sidebar. Floating over the page (the
    /// rail's or the peek's), it's a pill.
    @Entry var selectionMergesIntoPage = false
    /// The appearance the page's card is drawn in, whose color a merging selection takes until its page is read.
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

/// Where the open tabs (two in a split) and the tab list lie, for the sidebar to draw the open tab's selection: the
/// list's scroll view clips what's in it, so the selection, which runs out to the page and travels between rows, is
/// drawn by the sidebar, over the list.
struct OpenTabAnchors: PreferenceKey {
    struct Tab {
        /// The row: a tab, or a collapsed group wearing its open tab's selection.
        let id: String
        /// The tab whose page colors it.
        let tabID: String
        let bounds: Anchor<CGRect>
    }

    nonisolated(unsafe) static var defaultValue = OpenTabAnchors()
    var tabs: [Tab] = []
    var list: Anchor<CGRect>?

    nonisolated static func reduce(value: inout OpenTabAnchors, nextValue: () -> OpenTabAnchors) {
        let next = nextValue()
        value.tabs += next.tabs
        value.list = value.list ?? next.list
    }
}

extension SiteColor {
    static let white = SiteColor(red: 1, green: 1, blue: 1)

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .white
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }

    var resolved: Color.Resolved { Color.Resolved(red: Float(red), green: Float(green), blue: Float(blue)) }

    /// What the open tab wears: its page's own background at the left edge, where the tab meets it
    /// (`SiteEdges.left`). Until the page is read, the page card's color docked beside it, or white floating over the
    /// page.
    static func openTab(_ site: SiteColor?, merges: Bool, pageScheme: ColorScheme) -> SiteColor {
        if let site { return site }
        guard merges else { return .white }
        var card = SiteColor.white
        NSAppearance(named: pageScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            card = SiteColor(.textBackgroundColor)
        }
        return card
    }
}

/// The open tab's selection, in its site's color. Docked, it flows into the page; floating over the page, it's a
/// glass pill. When the open tab changes it travels to the new row: the edge ahead leads on a quicker spring, so it
/// stretches toward the row, overshoots a little and settles (`OpenTabIndicatorLayer`).
struct OpenTabIndicator: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.selectionMergesIntoPage) private var merges
    @Environment(\.pageColorScheme) private var pageScheme
    let anchors: OpenTabAnchors
    /// The open tabs' site colors, read by the sidebar in the same update as the rows' ink: the closure a preference
    /// draws in updates a frame later, so reading them there left the fill a frame behind its ink.
    let colors: [String: SiteColor]

    var body: some View {
        let colors = anchors.tabs.map { self.colors[$0.tabID] }
        GeometryReader { proxy in
            OpenTabIndicatorLayer(
                pieces: zip(anchors.tabs, colors).map { OpenTabPiece(id: $0.id, rect: proxy[$0.bounds], color: $1) },
                list: anchors.list.map { proxy[$0] }, size: proxy.size, merges: merges, split: browser.split != nil,
                fallback: SiteColor.openTab(nil, merges: merges, pageScheme: pageScheme))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct OpenTabPiece: Equatable {
    let id: String
    let rect: CGRect
    let color: SiteColor?
}

/// Draws the selection. One open tab travels between rows; a split's two snap, and with Reduce Motion they crossfade.
private struct OpenTabIndicatorLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pieces: [OpenTabPiece]
    let list: CGRect?
    let size: CGSize
    let merges: Bool
    /// A split's tabs snap, even when only one of them has a row (the other a favorite).
    let split: Bool
    let fallback: SiteColor

    /// The edge ahead (the bottom moving down, the top moving up) and the one behind, which catches up with a
    /// little overshoot.
    static let leadingEdge = Animation.spring(response: 0.30, dampingFraction: 0.62)
    static let trailingEdge = Animation.spring(response: 0.42, dampingFraction: 0.70)

    /// The row the travelling selection is at, and where its edges are.
    @State private var shown: String?
    @State private var edges = OpenTabEdges()
    /// The row it's travelling to, and which way.
    @State private var target = CGRect.zero
    @State private var downward = true
    /// A new selection that appears rather than travels: it scales and fades in, and the one before fades out.
    @State private var generation = 0
    /// When the selection last set off for a row, so a row that moves while it's on its way is followed on the springs.
    @State private var departed: ContinuousClock.Instant?

    private var travels: Bool { !reduceMotion && !split && pieces.count <= 1 }

    var body: some View {
        ZStack {
            if travels {
                if shown != nil {
                    OpenTabTopEdge(top: edges.top, bottom: edges.bottom, minX: edges.minX, maxX: edges.maxX,
                                   target: target, downward: downward, merges: merges,
                                   fill: pieces.first?.color ?? fallback)
                        .id(generation)
                        .transition(.scale(scale: 0.96, anchor: anchor(target)).combined(with: .opacity))
                }
            } else {
                ForEach(pieces, id: \.id) { piece in
                    OpenTabPieceView(rect: piece.rect, merges: merges, fill: piece.color ?? fallback)
                        .animation(SiteEdges.fade(reduceMotion: reduceMotion), value: piece.color ?? fallback)
                        .transition(.opacity)
                }
                // A split's tabs snap; Reduce Motion crossfades from one row to the next.
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : nil, value: pieces.map(\.id))
            }
        }
        .mask { maskPath }
        .onChange(of: pieces, initial: true) { old, new in update(from: old, to: new) }
        // Leaving a split whose other tab had no row: the one row left keeps its selection, which appears there.
        .onChange(of: travels) { _, travels in
            guard travels, shown == nil, pieces.count == 1, let piece = pieces.first else { return }
            snap(to: piece.rect)
            shown = piece.id
        }
    }

    /// Cut off where the tab list ends above and below, as its rows are; open to the right, where the open tab runs
    /// into the page.
    private var maskPath: Path {
        guard let list else { return Path(CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)) }
        return Path(CGRect(x: list.minX - 20, y: list.minY, width: list.width + SidebarStyle.pageReach + 40,
                           height: list.height))
    }

    private func anchor(_ rect: CGRect) -> UnitPoint {
        UnitPoint(x: size.width > 0 ? rect.midX / size.width : 0.5, y: size.height > 0 ? rect.midY / size.height : 0.5)
    }

    private func update(from old: [OpenTabPiece], to new: [OpenTabPiece]) {
        guard travels else { return shown = nil }
        guard let target = new.first else {
            // Its row is gone (a folder closed over it, or the open tab has no row): it fades out where it was.
            if shown != nil { withAnimation(.easeOut(duration: 0.15)) { shown = nil } }
            return
        }
        let previous = old.count == 1 ? old.first : nil
        if target.id == shown {
            // The same row moved (scrolling, resizing, text size): the selection sticks to it. While it's still on its
            // way there (the list scrolling a row into view as it opens), it keeps gliding to where the row is now.
            if previous?.rect != target.rect {
                if let departed, departed.duration(to: .now) < .milliseconds(450) {
                    glide(to: target.rect)
                } else {
                    snap(to: target.rect)
                }
            }
            return
        }
        let travel = shown != nil && previous.map { onScreen($0.rect) && onScreen(target.rect) } == true
        if travel {
            shown = target.id
            departed = .now
            downward = target.rect.midY > (edges.top + edges.bottom) / 2
            glide(to: target.rect)
        } else {
            // Nothing to travel from, or a row off screen: it appears at its row. Coming from a split, it snaps.
            snap(to: target.rect)
            if old.count > 1 {
                shown = target.id
            } else {
                withAnimation(.easeOut(duration: 0.18)) {
                    shown = target.id
                    generation += 1
                }
            }
        }
    }

    /// The edge ahead leads on the quicker spring; the one behind follows.
    private func glide(to rect: CGRect) {
        target = rect
        withAnimation(Self.leadingEdge) {
            if downward { edges.bottom = rect.maxY } else { edges.top = rect.minY }
            edges.minX = rect.minX
            edges.maxX = rect.maxX
        }
        withAnimation(Self.trailingEdge) {
            if downward { edges.top = rect.minY } else { edges.bottom = rect.maxY }
        }
    }

    private func onScreen(_ rect: CGRect) -> Bool { list.map { $0.intersects(rect) } ?? false }

    private func snap(to rect: CGRect) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            edges = OpenTabEdges(rect)
            target = rect
        }
        departed = nil
    }
}

private struct OpenTabEdges: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var minX: CGFloat = 0
    var maxX: CGFloat = 0

    init() {}
    init(_ rect: CGRect) {
        top = rect.minY
        bottom = rect.maxY
        minX = rect.minX
        maxX = rect.maxX
    }
}

/// The top edge (and the sides), animated on their own, so each edge can travel on its own spring.
private struct OpenTabTopEdge: View, Animatable {
    var top: CGFloat
    let bottom: CGFloat
    var minX: CGFloat
    var maxX: CGFloat
    let target: CGRect
    let downward: Bool
    let merges: Bool
    let fill: SiteColor

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(top, AnimatablePair(minX, maxX)) }
        set {
            top = newValue.first
            minX = newValue.second.first
            maxX = newValue.second.second
        }
    }

    var body: some View {
        OpenTabBottomEdge(top: top, bottom: bottom, minX: minX, maxX: maxX, target: target, downward: downward,
                          merges: merges, fill: fill)
    }
}

private struct OpenTabBottomEdge: View, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let top: CGFloat
    var bottom: CGFloat
    let minX: CGFloat
    let maxX: CGFloat
    let target: CGRect
    let downward: Bool
    let merges: Bool
    let fill: SiteColor

    /// The most the selection stretches, in rows, however far it travels.
    static let maxStretch: CGFloat = 2.5
    /// How far past its row an edge may overshoot, softly: a little bounce, the same over one row or twenty.
    static let overshoot: CGFloat = 4

    nonisolated var animatableData: CGFloat {
        get { bottom }
        set { bottom = newValue }
    }

    var body: some View {
        // The fill crossfades to a new site's color, on the same curve and in the same update as the row's ink
        // (`SelectedInk`), so the ink is measured against the color drawn at every frame. (A new document keeps the
        // colors before for a moment in `BrowserState.followSiteEdges`, so both see the same fill.)
        OpenTabPieceView(rect: rect, merges: merges, fill: fill)
            .animation(SiteEdges.fade(reduceMotion: reduceMotion), value: fill)
    }

    private var rect: CGRect {
        // Past its row, an edge eases out to at most `overshoot`.
        func soft(_ past: CGFloat) -> CGFloat { past > 0 ? Self.overshoot * tanh(past / Self.overshoot) : past }
        var top = top, bottom = bottom
        if downward {
            bottom = target.maxY + soft(bottom - target.maxY)
            top = target.minY + soft(top - target.minY)
        } else {
            top = target.minY - soft(target.minY - top)
            bottom = target.maxY - soft(target.maxY - bottom)
        }
        // Over a long way the edge behind is pulled along, so the selection never stretches past `maxStretch` rows.
        let longest = Self.maxStretch * target.height
        if bottom - top > longest {
            if downward { top = bottom - longest } else { bottom = top + longest }
        }
        return CGRect(x: minX, y: top, width: max(0, maxX - minX), height: max(0, bottom - top))
    }
}

/// One open tab's selection at `rect`: flowing into the page, or a glass pill. Its fill fades through the same
/// colors as the row's ink (`SelectedInk`), so the ink is chosen against the color on screen at every frame.
private struct OpenTabPieceView: View, Animatable {
    let rect: CGRect
    let merges: Bool
    var fill: SiteColor

    nonisolated var animatableData: SiteColor.AnimatableData {
        get { fill.animatableData }
        set { fill.animatableData = newValue }
    }

    var body: some View {
        let shape = OpenTabShape(rect: rect, merges: merges)
        if merges {
            shape.fill(fill.color)
        } else {
            GlassBead(shape: shape, selected: true, fill: fill.color)
        }
    }
}

/// The selection's outline at `rect` in its container, whatever frame it's given.
private nonisolated struct OpenTabShape: Shape {
    let rect: CGRect
    let merges: Bool

    func path(in _: CGRect) -> Path {
        merges ? MergingTabShape(radius: SidebarStyle.selectionRadius, reach: SidebarStyle.pageReach, flare: 12).path(in: rect)
            : RoundedRectangle(cornerRadius: SidebarStyle.selectionRadius, style: .continuous).path(in: rect)
    }
}

private struct GlassPanel<S: Shape>: ViewModifier {
    @Environment(\.insideGlassPanel) private var inside
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let shape: S
    let space: Space?
    /// Incognito has no space: its card is violet glass.
    let incognito: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if inside { content } else { card(content) }
    }

    private func card(_ content: Content) -> some View {
        let style = SpaceStyle(space, scheme: .light, solid: reduceTransparency)
        let palette = incognito ? nil : suitePaletteForPlainSpace(space)
        let dark = incognito ? scheme == .dark : palette.map { $0.scheme == .dark } ?? style.dark
        return content
            .background {
                ZStack {
                    if incognito {
                        if !reduceTransparency {
                            Rectangle().fill(.ultraThinMaterial)
                            // A little lighter than the window around it, so the card stands off the violet.
                            Color.white.opacity(dark ? 0.04 : 0.18)
                        }
                        SidebarGlass(color: SidebarGlass.incognitoColor, base: Color(white: 0.09))
                        if !reduceTransparency {
                            shape.stroke(SidebarGlass.incognitoColor.color.opacity(dark ? 0.4 : 0.3), lineWidth: 28).blur(radius: 22)
                        }
                    } else if let palette {
                        palette.ink(.main, contrast)
                        shape.stroke(palette.ink(.outline, contrast), lineWidth: contrast == .increased ? 2 : 1)
                    } else {
                        // The space exactly as Customize Space shows it: its colors, texture and light streak, only
                        // as see-through as its theme asks. The card stands off the window by its rim and shadow.
                        if !reduceTransparency && style.opacity < 1 { Rectangle().fill(.ultraThinMaterial) }
                        SpaceBackdrop(style: style, translucent: true)
                            .animation(reduceMotion ? nil : SidebarGlass.switchAnimation, value: space)
                    }
                    // The rim, under the rows: the open tab passes over it on its way to the page.
                    shape.stroke(LinearGradient(colors: [.white.opacity(dark ? 0.34 : 0.85), .white.opacity(dark ? 0.06 : 0.3),
                                                         .white.opacity(dark ? 0.1 : 0.4)],
                                                startPoint: .top, endPoint: .bottom),
                                 lineWidth: 2)
                    if contrast == .increased { shape.stroke(.primary.opacity(0.5), lineWidth: 2) }
                }
                .clipShape(shape)
                // In the space's own appearance, not the system's: its frost and lighting don't change with it.
                .environment(\.colorScheme, dark ? .dark : .light)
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
    /// A selected bead's color in place of white: the open tab's site color.
    var fill: Color?

    var body: some View {
        let dark = scheme == .dark || onDark
        let sheen: [Color] = selected ? fill.map { [$0, $0] } ?? [.white, Color(white: 0.96)]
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

/// The ink follows its fill's crossfade frame by frame, on the same curve as the selection (`SiteEdges.fade`), so it
/// is chosen against the color on screen, never the one the fill is heading to.
private struct SelectedInkFade: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selected: Bool
    let fill: SiteColor

    func body(content: Content) -> some View {
        content
            .modifier(SelectedInk(selected: selected, fill: fill))
            .animation(SiteEdges.fade(reduceMotion: reduceMotion), value: fill)
    }
}

private struct SelectedInk: ViewModifier, Animatable {
    let selected: Bool
    var fill: SiteColor

    nonisolated var animatableData: SiteColor.AnimatableData {
        get { fill.animatableData }
        set { fill.animatableData = newValue }
    }

    func body(content: Content) -> some View {
        if selected {
            let dark = fill.colorScheme == .dark
            let background = [fill.resolved]
            content
                .environment(\.colorScheme, fill.colorScheme)
                .foregroundStyle(Color(Contrast.legible(Color(white: dark ? 0.95 : 0.1).resolve(in: .init()), on: background)),
                                 Color(Contrast.legible(Color(white: dark ? 0.68 : 0.36).resolve(in: .init()), on: background)))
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
        .glassPanel(glassPanelShape, space: browser.currentSpace)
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
    @Environment(\.colorSchemeContrast) private var contrast
    let acted: () -> Void

    var body: some View {
        let palette = suitePaletteForPlainSpace(browser.currentSpace)
        let appearance = palette?.colorScheme ?? SpaceStyle.colorScheme(of: browser.currentSpace) ?? scheme
        let style = SpaceStyle(browser.currentSpace, scheme: appearance, solid: reduceTransparency)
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
        .environment(\.glassBeadsOnDark, palette.map { $0.scheme == .dark } ?? style.lightInk)
        .foregroundStyle(palette?.ink(.text, contrast) ?? style.foreground,
                         palette?.ink(.muted, contrast) ?? style.secondaryOnFills)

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
        RailButton(selected: browser.activeTabID == item.id, tint: tint,
                   fill: item.kind == .tab ? browser.siteEdges[item.id]?.left : nil) {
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
    /// A selected tab's site color, once its page is read; white until then, and for spaces.
    var fill: SiteColor?
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .selectedInk(selected, on: fill ?? .white)
                .frame(width: 40, height: 40)
                .background {
                    GlassBead(shape: Circle(), selected: selected, fill: fill?.color).opacity(selected || hovering ? 1 : 0.8)
                }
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

extension SiteColor {
    typealias AnimatableData = AnimatablePair<Double, AnimatablePair<Double, Double>>

    /// Its components, interpolated straight in sRGB: the selection's fill and its ink fade through the same colors.
    nonisolated var animatableData: AnimatableData {
        get { AnimatablePair(red, AnimatablePair(green, blue)) }
        set { self = SiteColor(red: newValue.first, green: newValue.second.first, blue: newValue.second.second) }
    }
}
