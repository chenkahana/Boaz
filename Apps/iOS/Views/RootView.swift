import BoazKit
import Darwin
import SwiftUI

/// One view tree for every posture, so folding never rebuilds the browser: `PostureLayout` places an optional tab
/// strip, the first pane (the same view in every posture) and, half-open, a second pane along the fold. Layout comes
/// from the window's shape and the hinge *status*. The angle measures motion, never selects a posture.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// The fold, while the window is on a screen that has one (the inner screen), even lying flat.
    @State private var fold: CGRect?
    /// The whole window, keyboard or not: what a posture is made of.
    @State private var window = CGSize.zero
    @State private var landscapeStatusCollapsed = false
    @State private var splitGate = DuoPostureGate()
    @State private var splitClockOrigin = ContinuousClock.now

    private var hingeSample: DuoPostureGate.Sample {
        DuoPostureGate.Sample(isPartiallyOpen: model.hinge?.status == .partiallyOpen,
                              hasFold: fold != nil, angle: model.hinge?.angle.degrees)
    }

    private var arrangement: PostureLayout.Arrangement {
        guard let fold else { return .single }
        if model.isSplit { return .split(fold: fold) }
        return .single
    }

    private var supportsCollapsingBarInUITest: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "BoazUITest") && defaults.bool(forKey: "BoazUITestCollapsingBar")
        #else
        return false
        #endif
    }

    var body: some View {
        @Bindable var model = model
        let arrangement = arrangement
        let sample = hingeSample
        let split = arrangement.isSplit
        let isPortrait = fold != nil && arrangement == .single && window.height >= window.width
        let isLandscape = fold != nil && arrangement == .single && window.width > window.height
        let isDuoCover = fold == nil && window.height > window.width &&
            (model.hinge.map { $0.status == .closed } ?? DuoHardware.isDuo)
        PostureLayout(arrangement: arrangement) {
            if case .strip = arrangement { TabStrip().layoutValue(key: PaneSlot.self, value: -1) }
            Pane(index: 0)
            if case .split = arrangement { Pane(index: 1).layoutValue(key: PaneSlot.self, value: 1) }
        }
        // Unfolded, the system squeezes its status into a ring around the camera: portrait draws a bar across the
        // top instead (`PortraitStatusBar`), landscape a floating pill. Split draws the same bar in each pane.
        .statusBarHidden(isPortrait || isLandscape || split)
        .ignoresSafeArea(.container, edges: isLandscape || split ? [.top, .leading, .trailing] : isPortrait ? .top : [])
        .overlay(alignment: .topTrailing) {
            // Give the switcher exclusive ownership of this corner while its Done button is present.
            // Removing the pill also removes its hit area and accessibility element, not just its pixels.
            if DuoLandscapeOverlay.showsStatusPill(isUnfoldedLandscape: isLandscape,
                                                   tabSwitcherOpen: model.showsCoverFlow) {
                LandscapeStatusPill(collapsed: $landscapeStatusCollapsed, site: focusedSite)
                    .padding(.top, 20)
                    .padding(.trailing, 16)
            }
        }
        // The keyboard doesn't move the fold: the panes keep to their halves and it comes up over them.
        .ignoresSafeArea(.keyboard, edges: arrangement == .single || arrangement.hasStrip ? [] : .all)
        .environment(\.listsTabsElsewhere, arrangement.hasStrip)
        // Unfolded and taller than wide: the bar gets out of the way while reading.
        .environment(\.collapsesBar, isPortrait || supportsCollapsingBarInUITest)
        .environment(\.posture, Posture(arrangement: arrangement, window: window))
        // A posture change resizes the panes; their pages are never animated to the new size.
        .transaction(value: Posture(arrangement: arrangement, window: window)) { $0.animation = nil }
        .background {
            if case .split(let fold) = arrangement {
                FoldFill(fold: fold)
                    .background { Color(.systemBackground).ignoresSafeArea(.container) }
            }
        }
        .onGeometryChange(for: CGRect?.self, of: {
            $0.reservedRegions(kind: .division, options: .includeInactive).first?.frame
        }) { fold = $0 }
        .background { Color.clear.onGeometryChange(for: CGSize.self, of: { $0.size }) { window = $0 }.ignoresSafeArea() }
        .overlay(alignment: .top) {
            if let toast = model.toast { ToastView(toast: toast).padding(.top, model.showsCoverFlow ? 64 : 8) }
        }
        .overlay {
            if model.searchTarget != nil { SearchPanel() }
        }
        .environment(\.isPrivateBrowsing, model.isIncognito)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.toast)
        .animation(BottomPanelStyle.motion, value: model.searchTarget)
        .sensoryFeedback(Haptics.tabClosed.feedback, trigger: model.toast) { _, new in new?.canUndo == true && new?.felt == false }
        // While a sheet is up, the alert has to come from there instead.
        .modifier(ShakeToUndo(isEnabled: model.sheet == nil && !model.showOnboarding))
        .sheet(item: $model.sheet, onDismiss: { model.sheetDidDismiss() }) { sheet in
            switch sheet {
            case .library: LibrarySheet()
            case .settings: SettingsSheet()
            }
        }
        .tidyAISheets()
        .sheet(item: $model.popup) { PopupSheet(popup: $0) }
        .sheet(item: $model.pdfDocument) { PDFViewerSheet(item: $0) }
        .fullScreenCover(isPresented: $model.showOnboarding) { OnboardingView() }
        .onChange(of: scenePhase) { _, phase in
            // Inactive, not background: Picture in Picture can only start while the app is still on screen.
            if phase != .background { model.sceneDidChange(isActive: phase == .active) }
            if phase == .active {
                model.reloadSidebar()
                model.archiveStaleTabs()
                model.registerDevice()
                Task { await model.sync?.syncNow() }
            }
        }
        .onHingeChange { _, new in model.hinge = new.hinge }
        // Every movement within .partiallyOpen restarts the full hold. Keep the current layout while waiting.
        // Loss of fold geometry and transitions out of .partiallyOpen exit the split immediately.
        .task(id: sample) {
            let elapsed = splitClockOrigin.duration(to: .now)
            let deadline = splitGate.observe(sample, at: elapsed)
            guard sample.canSplit else { model.setSplit(false); return }
            guard !model.isSplit, let deadline else { return }
            do { try await ContinuousClock().sleep(until: splitClockOrigin.advanced(by: deadline)) }
            catch { return }
            guard !Task.isCancelled, sample == hingeSample,
                  splitGate.canEnter(for: sample, deadline: deadline, at: splitClockOrigin.duration(to: .now)) else { return }
            model.setSplit(true)
        }
        // The strip lists the tabs; the carousel mustn't stay up over the pane beside it.
        .onChange(of: arrangement.hasStrip) { _, strip in
            if strip { model.showsCoverFlow = false }
        }
        .environment(\.isDuoCover, isDuoCover)
    }

    private var focusedSite: SiteColor? {
        guard let id = model.activeTabID else { return nil }
        return model.siteEdges[id]?.top
    }
}

/// The cover display can launch before SwiftUI has delivered a hinge. The current Duo's model identifier is a
/// local fallback for that case (including the 27.1 simulator); fold geometry still gates the active display.
private enum DuoHardware {
    static let isDuo: Bool = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
        #else
        var info = utsname()
        guard uname(&info) == 0 else { return false }
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self) == "iPhone19,4"
        }
        #endif
    }()
}

/// What a pane's size is made of. A change means the posture changed, which resizes the panes.
struct Posture: Hashable {
    var arrangement: PostureLayout.Arrangement = .single
    var window = CGSize.zero
}

nonisolated private enum PaneSlot: LayoutValueKey {
    /// -1 is the tab strip; panes are 0 and 1.
    static let defaultValue = 0
}

/// Places the strip and the panes. The strip takes the leading edge; half-open, the panes meet the fold on either side.
struct PostureLayout: Layout {
    enum Arrangement: Hashable {
        case single
        case strip(width: CGFloat)
        case split(fold: CGRect)

        var hasStrip: Bool { if case .strip = self { true } else { false } }
        var isSplit: Bool { if case .split = self { true } else { false } }
    }

    let arrangement: Arrangement

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let frame = frame(of: subview[PaneSlot.self], in: bounds)
            subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frame(of slot: Int, in bounds: CGRect) -> CGRect {
        switch arrangement {
        case .single:
            return bounds
        case .strip(let width):
            let (strip, pane) = bounds.divided(atDistance: width, from: .minXEdge)
            return slot < 0 ? strip : pane
        case .split(let fold):
            // The fold is in the layout's own coordinates; each pane stops at its edge.
            let fold = fold.offsetBy(dx: bounds.minX, dy: bounds.minY)
            guard let frames = DuoPaneGeometry.frames(in: bounds, fold: fold) else {
                return slot == 0 ? bounds : CGRect(origin: bounds.origin, size: .zero)
            }
            return slot == 0 ? frames.leading : frames.trailing
        }
    }
}

/// One browser: a tab's page and its bar, or the empty page, with the tab carousel over it. Half-open there are two;
/// the one the user last touched is the focused one.
private struct Pane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.collapsesBar) private var collapsesBar
    @Environment(\.posture) private var posture
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Preferences.tintWithSiteColorsKey) private var tintWithSiteColors = true
    let index: Int
    /// The side the next tab slides in from; set while the finger is still down, so the outgoing page
    /// has already rendered with it by the time the tab changes.
    @State private var pageDirection: Edge = .trailing
    @State private var bump = 0

    var body: some View {
        VStack(spacing: 0) {
            if collapsesBar || posture.arrangement.isSplit {
                if model.tab(inPane: index) == nil {
                    PortraitStatusBar(site: nil, fill: .clear).environment(\.colorScheme, EmptyBackdrop.scheme(model, scheme))
                } else {
                    PortraitStatusBar(site: statusSite)
                }
            }
            ZStack {
                if let tab = model.tab(inPane: index) {
                    TabBrowser(tab: tab, pageDirection: $pageDirection, bump: $bump)
                        .environment(\.isPrivateBrowsing, model.isPrivate(tab))
                        .id(tab.id)
                        .transition(pageTransition)
                } else {
                    EmptyBrowser().toolRail { axis in HomeBar(axis: axis) }
                }
            }
            .overlay {
                ZStack {
                    if model.showsCoverFlow, model.focusedPane == index {
                        TabCarousel().transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .animation(carouselMotion, value: model.showsCoverFlow)
            }
        }
        // Behind the status bar too, so an empty pane is one surface.
        .background { if model.tab(inPane: index) == nil { EmptyBackdrop() } }
        .sensoryFeedback(Haptics.tabChanged.feedback, trigger: bump)
        .environment(\.paneIndex, index)
        .simultaneousGesture(TapGesture().onEnded { model.focusPane(index) }, including: model.isSplit ? .all : .subviews)
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .move(edge: pageDirection),
                           removal: .move(edge: pageDirection == .trailing ? .leading : .trailing))
    }

    private var carouselMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .interpolatingSpring(duration: 0.42, bounce: 0.08)
    }

    private var statusSite: SiteColor? {
        guard tintWithSiteColors, let id = model.tabID(inPane: index) else { return nil }
        return model.siteEdges[id]?.top
    }
}

private struct LandscapeStatusPill: View {
    @Binding var collapsed: Bool
    let site: SiteColor?

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.25)) { collapsed.toggle() } } label: {
            HStack(spacing: 8) {
                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                if !collapsed {
                    StatusClock()
                    NetworkIndicator()
                    BatteryIndicator()
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(minWidth: collapsed ? 44 : 210, minHeight: 40)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.chrome(site?.color), in: .capsule)
        .chromeScheme(site)
        .accessibilityLabel(collapsed ? "Show Status" : "Hide Status")
    }
}

/// The fold between the two panes, in each page's own edge colors up to the middle of the fold.
private struct FoldFill: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.tintWithSiteColorsKey) private var tintWithSiteColors = true
    let fold: CGRect

    var body: some View {
        let across = fold.width > fold.height
        let halves = across ? fold.divided(atDistance: fold.height / 2, from: .minYEdge)
            : fold.divided(atDistance: fold.width / 2, from: .minXEdge)
        ZStack(alignment: .topLeading) {
            ForEach(0..<2, id: \.self) { pane in
                let rect = pane == 0 ? halves.slice : halves.remainder
                // An upright fold runs on under the home indicator, past the safe area the fold's frame stops at.
                fill(pane, across: across).frame(width: rect.width, height: across ? rect.height : nil)
                    .offset(x: rect.minX, y: across ? rect.minY : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: across ? [] : .bottom)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func fill(_ pane: Int, across: Bool) -> some View {
        if tintWithSiteColors, let edges = model.tabID(inPane: pane).flatMap({ model.siteEdges[$0] }) {
            if across {
                Rectangle().fill(pane == 0 ? edges.bottom.color : edges.top.color)
            } else {
                LinearGradient(colors: [edges.top.color, edges.bottom.color], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// Shake to undo, as the system does it: only with the Shake to Undo setting on, only with a tab to bring back,
/// and only after asking.
private struct ShakeToUndo: ViewModifier {
    @Environment(AppModel.self) private var model
    let isEnabled: Bool
    @State private var confirming = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
                guard isEnabled, UIApplication.shared.applicationSupportsShakeToEdit, model.canReopenClosedTab else { return }
                confirming = true
            }
            .alert("Undo Archive Tab?", isPresented: $confirming) {
                Button("Undo") { model.undoClose() }
                Button("Cancel", role: .cancel) {}
            }
    }
}

/// The browser with no tab open: a quiet wash of color and a way to open one.
private struct EmptyBrowser: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.paneIndex) private var pane
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let style = SpaceStyle(nil, scheme: scheme)
        let incognito = model.isIncognito
        let palette = incognito ? nil : SuiteThemeStore.shared.activePalette
        VStack(spacing: 18) {
            Image(systemName: incognito ? "eyeglasses" : "square.on.square")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle((palette?.ink(.accent, contrast) ?? style.tint).gradient)
            Text(incognito ? "Incognito" : "No Tab Open").font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(palette?.ink(.text, contrast) ?? .primary)
            Text(incognito ? "Pages you open here leave no history on this iPhone, and close when you leave Incognito."
                 : "Search or enter an address to open one.")
                .font(.callout).foregroundStyle(palette?.ink(.muted, contrast) ?? Theme.textSecondary).multilineTextAlignment(.center)
            Button("New Tab", systemImage: "plus") {
                model.focusPane(pane)
                model.beginSearch(.newTab)
            }
            .buttonStyle(.glass)
            .padding(.top, 4)
        }
        .padding(24)
        // The search panel is this button's answer; behind its scrim, a second "New Tab" would only compete.
        .opacity(model.searchTarget == nil ? 1 : 0)
        .accessibilityHidden(model.searchTarget != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, EmptyBackdrop.scheme(model, scheme))
    }
}

/// What an empty pane stands on (`EmptyBrowser` and the status bar above it).
private struct EmptyBackdrop: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    static func scheme(_ model: AppModel, _ system: ColorScheme) -> ColorScheme {
        model.isIncognito ? .dark : SuiteThemeStore.shared.activePalette?.colorScheme ?? system
    }

    var body: some View {
        Group {
            if model.isIncognito {
                SiteEdges.incognito.page.color
            } else if let palette = SuiteThemeStore.shared.activePalette {
                palette.ink(.background, contrast)
            } else {
                RadialGradient(colors: [SpaceStyle(nil, scheme: scheme).tint.opacity(scheme == .dark ? 0.22 : 0.14), .clear],
                               center: .center, startRadius: 0, endRadius: 420)
            }
        }
        .ignoresSafeArea()
    }
}
