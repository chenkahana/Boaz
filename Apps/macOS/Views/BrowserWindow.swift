import AppKit
import BoazKit
import SwiftUI
import WebKit

/// Arc's window: the space's gradient fills the whole window, the sidebar sits on it with the traffic lights,
/// and web content is an inset rounded card.
struct BrowserWindow: View {
    @Environment(MacModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private let nativeRestoration: MacModel.NativeWindowRestoration?
    private let initialTabID: String?
    @State private var consumedInitialTab = false
    private let claimsSavedWindow: Bool
    @State private var browser: BrowserState
    @AppStorage("sidebarWidth") private var sidebarWidth = 250.0
    @AppStorage(Preferences.sidebarLayoutKey) private var sidebarLayout = SidebarLayout.expanded
    @AppStorage(Preferences.skipsPinnedRemovalWarningKey) private var skipsPinnedRemovalWarning = false
    @AppStorage(AIFeatures.preferenceKey) private var showAIFeatures = true

    init(incognito: Bool) {
        nativeRestoration = nil
        initialTabID = nil
        claimsSavedWindow = true
        _browser = State(initialValue: BrowserState(incognito: incognito))
    }

    init(browser: BrowserState) {
        nativeRestoration = nil
        initialTabID = nil
        claimsSavedWindow = true
        _browser = State(initialValue: browser)
    }

    init(browser: BrowserState, nativeRestoration: MacModel.NativeWindowRestoration?, initialTabID: String? = nil) {
        self.initialTabID = initialTabID
        self.nativeRestoration = nativeRestoration
        claimsSavedWindow = false
        _browser = State(initialValue: browser)
    }

    /// Auto-collapse is on (Incognito keeps the full sidebar: it has no spaces for the rail to show).
    private var railed: Bool { sidebarLayout == .autoCollapse && !browser.isIncognito }

    var body: some View {
        @Bindable var browser = browser
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                if browser.sidebarVisible && railed {
                    // The rail's column; the rail itself, and the sidebar it opens to, lie over the page.
                    Color.clear.frame(width: SidebarRail.width)
                } else if browser.sidebarVisible {
                    SidebarView()
                        .frame(width: sidebarWidth)
                        // Docked beside the page, the open tab flows into the page's card.
                        .environment(\.selectionMergesIntoPage, true)
                        .zIndex(1)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                    SidebarResizeHandle(width: $sidebarWidth)
                }
                ContentArea()
                // A column, not an overlay: the page's card narrows as it does for a split, and nothing draws over it.
                if browser.askPanelVisible, AskChatPanel.isAvailable(browser) {
                    AskChatPanel()
                        .frame(width: AskChatPanel.width)
                        .padding(.vertical, 8)
                        .padding(.trailing, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            if browser.sidebarVisible && railed {
                AutoCollapseSidebar(expandedWidth: sidebarWidth)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
            if !browser.sidebarVisible { PeekingSidebar(width: sidebarWidth) }
        }
        #if BOAZ_CHROMIUM
        // Only the Chromium download delegate drives flights. The idle layer would obscure WebKit's
        // sidebar rows in accessibility hit testing, so don't mount it on that engine.
        .coordinateSpace(.named(DownloadFlight.space))
        .overlay { DownloadFlightLayer() }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(browser.isIncognito ? "Incognito window" : "Boaz window")
        .accessibilityIdentifier(browser.isIncognito ? "screen.incognito" : "screen.browser")
        .background { WindowBackdrop() }
        .overlay {
            if let mode = browser.commandMode {
                CommandBar(mode: mode)
                    .id(browser.commandSession)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .top).combined(with: .opacity))
            }
        }
        // Tags at the top right: local automation, and the zoom level for a moment after it changes.
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 6) {
                #if BOAZ_CHROMIUM
                if ChromiumAutomation.shared.status?.state == .ready {
                    Label("Automation enabled", systemImage: "terminal")
                        .font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .accessibilityLabel("Local automation enabled for all profiles, including private windows")
                }
                #endif
                if let level = browser.zoomTag {
                    Label(level.formatted(.percent.precision(.fractionLength(0))), systemImage: level < 1 ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .font(.caption.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .transition(.opacity)
                        .accessibilityLabel("Zoom \(level.formatted(.percent.precision(.fractionLength(0))))")
                }
            }
            .padding(10)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: browser.zoomTag)
        }
        .overlay(alignment: .bottom) { ToastView() }
        #if BOAZ_CHROMIUM
        .overlay(alignment: .bottomTrailing) { PinNameOffer(browser: browser) }
        #endif
        .motion(.emphasized, value: browser.commandMode)
        .background { AlternateShortcuts() }
        .background(WindowAccessor { browser.attach($0); nameWindow() })
        .ignoresSafeArea()
        .frame(minWidth: 720, minHeight: 460)
        .environment(browser)
        .focusedSceneValue(browser)
        // Names the window in the Window menu, Mission Control and VoiceOver; the title bar itself stays hidden.
        .navigationTitle(windowTitle)
        .onChange(of: windowTitle) { nameWindow() }
        // Pages repaint in the new appearance, and the open tab takes their new colors.
        .onChange(of: scheme) { browser.appearanceChanged() }
        .onChange(of: browser.activeURL, initial: true) { browser.advertiseHandoff() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow) === browser.window { browser.advertiseHandoff() }
        }
        .preferredColorScheme(browser.isIncognito ? .dark : nil)
        .environment(\.isPrivateBrowsing, browser.isIncognito)
        .sheet(item: $browser.spaceEditor) { request in MacSpaceEditor(request: request).environment(model).environment(browser) }
        .sheet(isPresented: $browser.showImport) {
            ArcImportView(store: model.store,
                          applyKeyBindings: { try MacModel.shared.keyBindings.applyArcKeyBindings(fileURL: $0) })
        }
        .sheet(item: $browser.onboarding) { OnboardingView(start: $0).environment(model).environment(browser) }
        .sheet(item: $browser.rename) { request in RenameSheet(request: request).environment(browser) }
        .sheet(item: $browser.ai) { MacAISheet(request: $0).environment(model).environment(browser) }
        .sheet(item: $browser.popup) { PopupSheet(popup: $0) }
        .devToolsSheets(browser)
        #if !BOAZ_CHROMIUM
        .sheet(item: $browser.extensionSheet) { sheet in
            Group {
                switch sheet {
                case .manage: ExtensionsManagerView()
                case .confirm(let pending): ConfirmExtensionView(pending: pending)
                case .webStore(let text):
                    #if DIRECT_DISTRIBUTION
                    WebStoreInstallView(text: text)
                    #else
                    let _ = text
                    #endif
                }
            }
            .environment(browser)
        }
        #endif
        .confirmationDialog("Delete \"\(browser.spaceToDelete?.title ?? "")\"?",
                            isPresented: Binding { browser.spaceToDelete != nil } set: { if !$0 { browser.spaceToDelete = nil } },
                            titleVisibility: .visible, presenting: browser.spaceToDelete) { space in
            Button("Delete Space", role: .destructive) { model.deleteSpace(space) }
        } message: { space in
            Text(model.deletionMessage(for: space))
        }
        .confirmationDialog("Remove \"\(browser.pinnedTabToRemove.flatMap { $0.title ?? $0.url?.host() } ?? "Tab")\" from Pinned?",
                            isPresented: Binding { browser.pinnedTabToRemove != nil } set: { if !$0 { browser.pinnedTabToRemove = nil } },
                            titleVisibility: .visible, presenting: browser.pinnedTabToRemove) { tab in
            Button("Remove", role: .destructive) { browser.removePinned(tab) }
        } message: { _ in
            Text("It moves to the Archive.")
        }
        .dialogSuppressionToggle(isSuppressed: $skipsPinnedRemovalWarning)
        .onAppear { model.registerOpenWindow(openWindow) }
        // "Show AI features" off closes Ask Boaz and forgets its conversations; turning it back on doesn't reopen it.
        .onChange(of: showAIFeatures) {
            guard !showAIFeatures else { return }
            browser.askPanelVisible = false
            browser.dropAskConversations()
        }
        .onChange(of: browser.currentSpaceID) { if !browser.isIncognito { model.saveOpenWindows() } }
        .onChange(of: browser.activeTabID) { if !browser.isIncognito { model.saveOpenWindows() } }
        .task {
            if !browser.isIncognito { model.beginRestoring() }
            var restorationFinished = false
            defer {
                if !browser.isIncognito { model.endRestoring() }
                if let nativeRestoration {
                    model.finishNativeRestoration(nativeRestoration, succeeded: restorationFinished)
                }
            }
            // Welcome can go up before the library has loaded; a URL to open has to wait for it.
            while model.sidebar.spaces.isEmpty && model.loadError == nil && !model.needsOnboarding {
                if !claimsSavedWindow && Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if model.needsOnboarding && !browser.isIncognito {
                model.needsOnboarding = false
                browser.onboarding = .welcome
            }
            while model.sidebar.spaces.isEmpty && model.loadError == nil {
                if !claimsSavedWindow && Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !claimsSavedWindow && Task.isCancelled { return }
            let savedWindow = browser.isIncognito ? nil : (claimsSavedWindow ? model.claimSavedWindow() : nativeRestoration?.saved)
            if !browser.isIncognito, let saved = savedWindow {
                browser.devToolsDockSide = ["right", "bottom", "left", "undocked"].contains(saved.devToolsDockSide ?? "")
                    ? saved.devToolsDockSide! : "right"
                browser.devToolsLastDockSide = ["right", "bottom", "left"].contains(saved.devToolsLastDockSide ?? "")
                    ? saved.devToolsLastDockSide! : "right"
                browser.restoreChromiumDockPreferences?(browser.devToolsDockSide, browser.devToolsLastDockSide)
                #if BOAZ_CHROMIUM
                let nativeProfile = browser.chromiumProfileIdentity?.id
                #else
                let nativeProfile: String? = nil
                #endif
                if let id = saved.spaceID, let space = model.space(id),
                   nativeProfile == nil || space.profileID == nativeProfile { browser.currentSpaceID = id }
                if let tab = browser.tab(saved.tabID),
                   nativeProfile == nil || (tab.profileID ?? "default") == nativeProfile { browser.activate(tab) }
                for _ in 0..<25 where browser.window == nil { try? await Task.sleep(for: .milliseconds(20)) }
                if let frame = saved.frame { browser.window?.setFrame(from: frame) }
                if saved.minimized == true { browser.window?.miniaturize(nil) }
            }
            restorationFinished = !Task.isCancelled
            if claimsSavedWindow { browser.consumePendingURL() }
            #if BOAZ_CHROMIUM
            if !claimsSavedWindow, !consumedInitialTab, let initialTabID, !Task.isCancelled {
                consumedInitialTab = true
                if let tab = browser.tab(initialTabID),
                   (tab.profileID ?? "default") == browser.chromiumProfileIdentity?.id {
                    browser.activate(tab)
                } else {
                    model.showToast("This tab or its profile is no longer available.")
                }
            }
            #endif
        }
    }

    /// The DMG's window is AppKit's own, which `navigationTitle` doesn't reach.
    private func nameWindow() {
        #if BOAZ_CHROMIUM
        browser.window?.title = windowTitle
        #endif
    }

    /// Private tabs keep their titles out of system UI, as the sidebar does.
    private var windowTitle: String {
        if browser.isIncognito { return "Incognito" }
        if let failure = browser.activeFailure { return failure.url?.host() ?? "Can't Open This Page" }
        return browser.activeTab.flatMap { $0.title ?? $0.url?.host() } ?? browser.currentSpace?.title ?? "Boaz"
    }
}

/// Extra bindings Arc also answers to for split view (⌘⇧= and ⌃⇧D) beside the menu's ⌃⇧=.
private struct AlternateShortcuts: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        ZStack {
            Button("") { browser.toggleSplit() }.keyboardShortcut("=", modifiers: [.command, .shift])
            Button("") { browser.toggleSplit() }.keyboardShortcut("d", modifiers: [.control, .shift])
            // ⌘= as well as the menu's ⌘+, as Safari does.
            Button("") { browser.zoom(.in) }.keyboardShortcut("=", modifiers: .command).disabled(browser.activeTab == nil)
            Button("") { browser.commandMode = nil; browser.closePeek(); browser.findVisible = false }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(browser.commandMode == nil && browser.peek == nil && !browser.findVisible)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The app theme may draw a plain Space, but never overwrites a saved background or a pinned appearance.
@MainActor func suitePaletteForPlainSpace(_ space: Space?) -> SuitePalette? {
    if let space, space.themeJSON != nil, !StarterLibrary.hasUntouchedAppearance(space) { return nil }
    return SuiteThemeStore.shared.activePalette
}

/// Space gradient behind everything; incognito gets a dark violet wash.
struct WindowBackdrop: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// What the translucent gradient blurs: other windows, or for the peeking sidebar the page beneath it.
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    var body: some View {
        let style = SpaceStyle(browser.currentSpace, scheme: scheme)
        let palette = browser.isIncognito ? nil : suitePaletteForPlainSpace(browser.currentSpace)
        return Group {
            if let palette {
                palette.ink(.background, contrast)
            } else if browser.isIncognito {
                LinearGradient(colors: [Color(white: 0.09), Color(red: 0.16, green: 0.12, blue: 0.3)],
                               startPoint: .top, endPoint: .bottom)
            } else {
                SpaceBackdrop(style: style, translucent: true)
            }
        }
        // A translucent theme lets the desktop's colors through: the lighter blur shows more of them.
        .background {
            if palette == nil {
                BlurredBackdrop(blending: blending,
                                material: !browser.isIncognito && style.opacity < 1 ? .fullScreenUI : .underWindowBackground,
                                dark: browser.isIncognito ? nil : style.dark)
            }
        }
        .motion(.emphasized, value: browser.currentSpace)
    }
}

/// A space's backdrop: its gradient, texture and light streak. In the window it lets as much of the desktop show
/// through as the theme asks, over the blur.
struct SpaceBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let style: SpaceStyle
    var streakRadius: CGFloat = 520
    var translucent = false

    var body: some View {
        ZStack {
            style.gradient
            TextureOverlay(texture: style.texture, amount: style.textureAmount)
            if style.lightStreak { LightStreak(radius: streakRadius, opacity: style.streakOpacity) }
        }
        .compositingGroup()
        // Reduce Transparency turns the system blur a flat grey: the theme turns solid rather than wash out over it.
        .opacity(translucent && !reduceTransparency ? style.opacity : 1)
        // Lit for the space's own appearance (the light streak), not the system's.
        .environment(\.colorScheme, style.dark ? .dark : .light)
    }
}

/// Soft light from the top-left corner, like Arc's vibrant themes; a theme option, off by default.
struct LightStreak: View {
    var radius: CGFloat = 520
    /// Its white at its brightest (`SpaceStyle.streakOpacity`).
    let opacity: Double

    var body: some View {
        RadialGradient(colors: [.white.opacity(opacity), .clear],
                       center: .topLeading, startRadius: 0, endRadius: radius)
            .allowsHitTesting(false)
    }
}

/// Hover the left edge with the sidebar hidden to slide it out over the content.
private struct PeekingSidebar: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let width: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { withMotion(.emphasized) { browser.sidebarPeeking = true } }
                }
            if browser.sidebarPeeking {
                // The sidebar is its own floating glass card; here it floats over the page.
                SidebarView()
                    .frame(width: width)
                    .onHover { inside in
                        if !inside { withMotion(.emphasized) { browser.sidebarPeeking = false } }
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
        }
    }
}

private struct SidebarResizeHandle: View {
    @Binding var width: Double

    var body: some View {
        Rectangle()
            .fill(.clear)
            .frame(width: 6)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .trailing))
            .modifier(SidebarResizing(width: $width))
    }
}

// MARK: Content

private struct ContentArea: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One layout for single and split so a pane keeps its identity (and its WebView) when a split opens or
    /// closes: a WebPage can only be hosted by one WebView at a time. For the same reason panes have no
    /// removal transition.
    private var panes: [SidebarItem] {
        if let split = browser.split, let leading = browser.tab(split.leading), let trailing = browser.tab(split.trailing) {
            return [leading, trailing]
        }
        return browser.activeTab.map { [$0] } ?? []
    }

    var body: some View {
        let panes = self.panes
        let isSplit = panes.count == 2
        let tint = SpaceStyle(browser.currentSpace, scheme: scheme).tint
        ZStack {
            if panes.isEmpty {
                EmptyContent().webCard()
            } else {
                GeometryReader { proxy in
                    let available = max(proxy.size.width - 8, 1)
                    HStack(spacing: 0) {
                        ForEach(Array(panes.enumerated()), id: \.element.id) { index, tab in
                            if index == 1 { SplitDivider(width: available) }
                            VStack(spacing: 0) {
                                if let url = browser.fullAddress(of: tab) { FullAddressBar(tabID: tab.id, url: url) }
                                TabPane(tab: tab, inSplit: isSplit)
                            }
                                .webCard(focused: isSplit && browser.activeTabID == tab.id, tint: tint)
                                .frame(width: isSplit && index == 0 ? available * (browser.split?.fraction ?? 0.5) : nil)
                        }
                    }
                }
            }
            #if DIRECT_DISTRIBUTION && !BOAZ_CHROMIUM
            WebStoreBanner().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            #endif
            if let peek = browser.peek {
                Group {
                    #if BOAZ_CHROMIUM
                    if let native = peek.nativePage, let adapter = native.adapter as? ChromiumEnginePageAdapter {
                        ChromiumPeekView(adapter: adapter, backdrop: peek.backdrop)
                    } else if let page = peek.page {
                        PeekOverlay(page: page)
                    }
                    #else
                    if let page = peek.page { PeekOverlay(page: page) }
                    #endif
                }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .padding(.vertical, 8)
        .padding(.trailing, 8)
        .padding(.leading, browser.sidebarVisible ? 0 : 8)
    }
}

extension View {
    /// The rounded, slightly lifted card web content sits in, concentric with the window's corners. The floor is a
    /// tile's radius, not a card's: on a window whose corner less the inset is under 12 pt, 12 read rounder than it.
    func webCard(focused: Bool = false, tint: Color = .accentColor) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(Radius.tile)), isUniform: true)
        return self
            .clipShape(shape)
            .overlay {
                shape.stroke(focused ? tint.opacity(0.9) : .black.opacity(0.08), lineWidth: focused ? 2 : 0.5)
            }
            // Cast by the card's shape, not by the page, so it isn't drawn again each time the page redraws.
            .background {
                shape.fill(Color(nsColor: .textBackgroundColor)).shadow(color: .black.opacity(0.16), radius: 5, y: 1)
            }
    }
}

/// Customize Space's "Show the full address": the page's whole address above it, there whether or not it's being
/// edited, while the address matches the space's pattern (Arc's Dev Tabs, per space). Clicking it edits the address.
private struct FullAddressBar: View {
    @Environment(BrowserState.self) private var browser
    let tabID: String
    let url: URL

    var body: some View {
        Button {
            browser.focusPane(tabID)
            browser.commandMode = .currentTab
        } label: {
            Text(url.absoluteString)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .help(url.absoluteString)
        .accessibilityIdentifier("page.fullAddress")
        .accessibilityLabel("Full address")
        .accessibilityValue(url.absoluteString)
    }
}

private struct EmptyContent: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    var body: some View {
        let style = SpaceStyle(browser.currentSpace, scheme: scheme)
        let palette = browser.isIncognito ? nil : suitePaletteForPlainSpace(browser.currentSpace)
        return VStack(spacing: 18) {
            Group {
                if browser.isIncognito {
                    Image(systemName: "eyeglasses").font(.system(size: 54, weight: .light))
                    Text("Incognito").font(.system(.title, design: .rounded, weight: .bold))
                    Text("Tabs here don't save history, cookies or site data.").foregroundStyle(.secondary)
                } else if let space = browser.currentSpace {
                    SpaceIcon(space: space, size: 54)
                    Text(space.title).font(.system(.title, design: .rounded, weight: .bold))
                        .foregroundStyle(palette?.ink(.text, contrast) ?? .primary)
                }
            }
            .id(browser.isIncognito ? "incognito" : browser.currentSpace?.id)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))

            Button { browser.commandMode = .newTab } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text("Search or enter address").foregroundStyle(.secondary)
                    Spacer(minLength: 24)
                    if let shortcut = model.keyBindings.shortcut(.newTab) {
                        Text(shortcut.displayString).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .frame(width: 340)
                .modifier(EmptySearchChrome(palette: palette))
                .scaleEffect(hovering && !reduceMotion ? 1.02 : 1)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .motion(.quick, value: hovering)
            .accessibilityLabel("New Tab")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // A wash of the space's colour so an empty window still feels like that space.
            if let palette {
                palette.ink(.background, contrast)
            } else if !browser.isIncognito {
                // Smoothstep opacity, sampled at quarter stops, avoids an abrupt edge on wide windows.
                let opacity = scheme == .dark ? 0.22 : 0.16
                RadialGradient(stops: [
                    .init(color: style.tint.opacity(opacity), location: 0),
                    .init(color: style.tint.opacity(opacity * 0.84375), location: 0.25),
                    .init(color: style.tint.opacity(opacity * 0.5), location: 0.5),
                    .init(color: style.tint.opacity(opacity * 0.15625), location: 0.75),
                    .init(color: style.tint.opacity(0), location: 1)
                ], center: .center, startRadius: 0, endRadius: 520)
            }
        }
        .motion(.emphasized, value: browser.currentSpace?.id)
    }
}

private struct EmptySearchChrome: ViewModifier {
    let palette: SuitePalette?

    @ViewBuilder func body(content: Content) -> some View {
        if let palette { content.modifier(SuiteChromeSurface(palette: palette, shape: Capsule())) }
        else { content.glassEffect(.regular.interactive(), in: .capsule) }
    }
}

/// Past a limit the drag still moves, a little and with growing resistance, up to `stretch`; letting go settles back.
func rubberBand(_ value: CGFloat, in limits: ClosedRange<CGFloat>, stretch: CGFloat) -> CGFloat {
    let over = value > limits.upperBound ? value - limits.upperBound : value < limits.lowerBound ? value - limits.lowerBound : 0
    guard over != 0 else { return value }
    let pulled = stretch * (1 - 1 / (abs(over) / stretch + 1))
    return (over > 0 ? limits.upperBound : limits.lowerBound) + (over > 0 ? pulled : -pulled)
}

private struct SplitDivider: View {
    @Environment(BrowserState.self) private var browser
    let width: CGFloat
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        Capsule()
            // Visible at rest, so a split always shows where to drag; brighter under the pointer.
            .fill(.white.opacity(hovering ? 0.7 : 0.25))
            .frame(width: 3, height: 44)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let origin = start ?? browser.split?.fraction ?? 0.5
                    start = origin
                    var next = rubberBand(origin + value.translation.width / width, in: 0.2...0.8, stretch: 0.03)
                    // The middle holds the divider for a moment, so even halves are easy to land on.
                    if abs(next - 0.5) < 0.02 { next = 0.5 }
                    // A tick at the limits and as the divider reaches or passes the middle.
                    if let old = browser.split?.fraction, next != old,
                       [0.2, 0.5, 0.8].contains(where: { (old - $0) * (next - $0) <= 0 }) { Haptics.snap.play() }
                    browser.split?.fraction = next
                }
                .onEnded { _ in
                    start = nil
                    withMotion(.gesture(velocity: 0)) { browser.split?.fraction = min(0.8, max(0.2, browser.split?.fraction ?? 0.5)) }
                })
            // Double-click evens the panes, as in Finder's column dividers.
            .onTapGesture(count: 2) {
                withMotion(.standard) { browser.split?.fraction = 0.5 }
                Haptics.snap.play()
            }
            // A slider to VoiceOver: it reads the split and adjusts it.
            .accessibilityRepresentation {
                Slider(value: Binding { browser.split?.fraction ?? 0.5 } set: { browser.split?.fraction = $0 },
                       in: 0.2...0.8) { Text("Split Divider") }
            }
            .accessibilityAction(named: "Even Panes") { browser.split?.fraction = 0.5 }
    }
}

/// Floating preview for links that would leave a pinned tab.
private struct PeekOverlay: View {
    @Environment(BrowserState.self) private var browser
    let page: WebPage

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
                .onTapGesture { browser.closePeek() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: page.url?.scheme == "https" && page.serverTrust != nil ? "lock.fill" : "globe")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(page.title.isEmpty ? (page.url?.host() ?? "Loading…") : page.title)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    Spacer()
                    HoverIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open as Tab") { browser.promotePeek() }
                    HoverIconButton(symbol: "xmark", help: "Close", hint: "Close (Esc)") { browser.closePeek() }
                }
                .padding(.horizontal, 12).frame(height: 38)
                WebView(page)
                    .overlay(alignment: .top) { LoadingGlow(progress: page.estimatedProgress, isLoading: page.isLoading, height: 2.5) }
            }
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius: Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.3)))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("screen.peek")
            .padding(.horizontal, 56).padding(.vertical, 32)
        }
    }
}

// MARK: Shared bits

struct HoverIconButton: View {
    let symbol: String
    /// Spoken label and tooltip; `hint` (with a shortcut) replaces the tooltip when given.
    let help: String
    var hint: String?
    var size: CGFloat = 26
    /// Each change plays a catch on the symbol (`BasketCatch`).
    var bounce = 0
    /// Which way the catch tips the symbol (`BasketCatch.tilt`).
    var tilt = 1.0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .modifier(BasketCatch(trigger: bounce, tilt: tilt))
                .frame(width: size, height: size)
                .background(.primary.opacity(hovering ? 0.12 : 0), in: .rect(cornerRadius: Radius.icon, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint ?? help)
        .accessibilityLabel(help)
        .linePart(symbol, label: help, press: action)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Shows the site's real favicon once known, falling back to a tinted letter tile (no third-party
/// favicon service; same as iOS).
struct SiteMonogram: View {
    let url: URL?
    let tint: Color
    var size: CGFloat = 16

    var body: some View {
        FaviconTile(url: url, tint: tint, size: size, letterScale: 0.6)
    }
}

private struct ToastView: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    /// Bumped when this window becomes or stops being key, which SwiftUI doesn't observe on its own: a toast shown
    /// while Boaz was coming forward (a link from another app) appears once its window is key.
    @State private var keyChanges = 0

    var body: some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if note.object as? NSWindow === browser.window { keyChanges += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                guard note.object as? NSWindow === browser.window else { return }
                // A scoped toast (the stopped notice) is one-shot: leaving its window ends it, so refocusing doesn't replay it.
                if let scope = model.toast?.scope, scope.browser == ObjectIdentifier(browser) { model.toast = nil }
                keyChanges += 1
            }
            .onChange(of: browser.spaceID) {
                // Likewise, leaving the Space a scoped toast was shown in ends it, so returning doesn't replay it.
                if let scope = model.toast?.scope, scope.browser == ObjectIdentifier(browser), scope.space != browser.spaceID {
                    model.toast = nil
                }
            }
    }

    /// A scoped toast shows only in its own window and Space; an unscoped one shows wherever the key window is.
    private func belongsHere(_ toast: MacModel.Toast) -> Bool {
        guard let scope = toast.scope else { return true }
        return scope.browser == ObjectIdentifier(browser) && scope.space == browser.spaceID
    }

    @ViewBuilder private var content: some View {
        let _ = keyChanges
        if let toast = model.toast, browser.window?.isKeyWindow ?? true, belongsHere(toast) {
            HStack(spacing: 12) {
                Text(toast.message).font(.callout.weight(.medium))
                if toast.canUndo {
                    Button("Undo") { if !AIUndo.perform(for: toast.id) { browser.reopenClosedTab() }; model.toast = nil }
                        .buttonStyle(.plain).font(.callout.weight(.bold)).foregroundStyle(.tint)
                        .help(model.keyBindings.hint("Reopen Closed Tab", .reopenClosedTab))
                }
                if let action = toast.action {
                    Button(action.title) { model.toast = nil; action.perform() }
                        .buttonStyle(.plain).font(.callout.weight(.bold)).foregroundStyle(.tint)
                        .accessibilityIdentifier("toast.action")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("screen.toast")
        }
    }
}

#if BOAZ_CHROMIUM
/// Kept in its own window until acted on or the pinned page is no longer eligible. No timer or default action.
private struct PinNameOffer: View {
    let browser: BrowserState
    private let namer = PinnedTabNamer.shared

    var body: some View {
        let suggestion = namer.suggestion(in: browser)
        Group {
            if let suggestion {
                offer(suggestion)
            }
        }
        .onChange(of: suggestion?.id) { _, newID in
            if newID == nil { namer.invalidate(in: browser) }
        }
        .onDisappear { namer.closeOffer(in: browser) }
    }

    private func offer(_ suggestion: PinnedTabNamer.Suggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suggested pin name").font(.caption)
            Text(suggestion.title).font(.headline)
            Text("Saved pin names sync if iCloud is on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Dismiss") { namer.dismiss(in: browser, id: suggestion.id) }
                Button("Use Name") { namer.useName(in: browser, id: suggestion.id) }
                    .accessibilityLabel(Text("Use pin name \(suggestion.title)"))
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.trailing, 20)
        .padding(.bottom, 72)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.pinNameOffer")
        .onAppear {
            AccessibilityNotification.Announcement(String(localized: "A suggested pin name is available.")).post()
        }
        .id(suggestion.id)
    }
}
#endif

private struct RenameSheet: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State var request: BrowserState.RenameRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename").font(.headline)
            TextField("Name", text: $request.text).textFieldStyle(.roundedBorder).frame(width: 280).onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.renameSheet")
    }

    private func save() {
        let text = request.text.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            switch request.target {
            case .item(let item): browser.model.rename(item, to: text)
            case .space(var space):
                if let latest = browser.model.space(space.id) { space = latest }
                space.title = text
                browser.model.update(space)
            }
        }
        dismiss()
    }
}

/// Hands the hosting NSWindow to the window's state once it exists.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { onWindow(window) } }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let window = view.window { onWindow(window) } }
    }
}

/// A blur under the backdrop's translucent gradient, so what shows through is a wash of color, never legible
/// text from another window.
private struct BlurredBackdrop: NSViewRepresentable {
    let blending: NSVisualEffectView.BlendingMode
    var material = NSVisualEffectView.Material.underWindowBackground
    /// The space's own appearance for the blur under a see-through theme, or nil for the system's.
    var dark: Bool?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = StillEffectView()
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.blendingMode = blending
        view.material = material
        view.appearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
    }

    /// A drag on empty backdrop doesn't move the window, as it didn't before the blur was there.
    private final class StillEffectView: NSVisualEffectView {
        override var mouseDownCanMoveWindow: Bool { false }
    }
}

/// Customize Space (the shared space editor), saving through the store; a new space opens as soon as it's created.
private struct MacSpaceEditor: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    let request: BrowserState.SpaceEditorRequest

    var body: some View {
        Group {
            if let id = request.spaceID {
                if let space = model.space(id) {
                    SpaceEditor(mode: .edit(space, canDelete: model.sidebar.spaces.count > 1),
                                deleteMessage: model.deletionMessage(for: space),
                                sites: model.routes(in: space).map { SiteRuleInput.label($0.host, $0.pathPrefix) },
                                onSaveSites: { model.saveRoutes($0, in: space) },
                                fullAddress: model.fullAddressPattern(in: space) ?? "",
                                onSaveFullAddress: { model.saveFullAddressPattern($0, in: space) }) { title, icon, themeJSON in
                        try? model.store?.updateSpace(space.id, title: title, icon: icon, themeJSON: themeJSON)
                    } onDelete: {
                        model.deleteSpace(space)
                    } onPreview: {
                        browser.themePreview = $0
                    }
                } else {
                    // The space was deleted while its editor was open, here or on another Mac: there's nothing to edit.
                    Color.clear.frame(width: 1, height: 1).onAppear { browser.spaceEditor = nil }
                }
            } else if let profileID = browser.currentSpace?.profileID ?? model.sidebar.profiles.first(where: \.isDefault)?.id
                        ?? model.sidebar.profiles.first?.id {
                SpaceEditor(mode: .create) { title, icon, themeJSON in
                    guard let space = try? model.store?.createSpace(title: title, icon: icon, palette: .defaultPalette,
                                                                    themeJSON: themeJSON, profileID: profileID) else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        browser.switchSpace(to: space.id)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.spaceEditor")
    }
}
