import AppKit
import BoazKit
import Network
import SwiftUI
import WebKit

struct TabPane: View {
    @Environment(BrowserState.self) private var browser
    let tab: SidebarItem
    let inSplit: Bool

    var body: some View {
        #if BOAZ_CHROMIUM
        if browser.engineKind(for: tab) == .chromium {
            ChromiumTabPane(tab: tab, inSplit: inSplit).id(tab.id + ":chromium")
        } else {
            RoutedWebKitPane(tab: tab, inSplit: inSplit).id(tab.id + ":webkit")
        }
        #else
        WebKitTabPane(tab: tab, inSplit: inSplit, page: browser.page(for: tab))
        #endif
    }
}

#if BOAZ_CHROMIUM
private struct RoutedWebKitPane: View {
    @Environment(BrowserState.self) private var browser
    let tab: SidebarItem
    let inSplit: Bool
    @State private var page: WebPage?
    @State private var failed = false
    var body: some View {
        Group {
            if let page { WebKitTabPane(tab: tab, inSplit: inSplit, page: page) }
            else if failed {
                ContentUnavailableView(PageFailureKind.unreachable.title, systemImage: PageFailureKind.unreachable.symbol,
                    description: Text("Boaz couldn't open this page's video player."))
            } else { ProgressView("Opening page…") }
        }.task(id: tab.id) {
            do {
                let engine = try browser.enginePage(for: tab)
                guard let adapter = engine.adapter as? WebKitEnginePageAdapter else { failed = true; return }
                page = adapter.page
            } catch { failed = true }
        }
    }
}

private struct ChromiumTabPane: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: SidebarItem
    let inSplit: Bool
    @State private var engine: EnginePage?
    @State private var failure: String?
    @State private var hovering = false
    private struct OfflineFailure: Equatable {
        let page: BoazHostPage
        let navigation: UInt64
        let url: URL?
    }
    @State private var recoveryDocument: OfflineFailure?
    @State private var attemptedOfflineURLs: Set<URL?> = []
    @State private var revealedSurface: String?
    /// The site a load has waited on for a second without painting.
    @State private var waitingHost: String?

    var body: some View {
        VStack(spacing: 0) {
            if inSplit {
                let focused = browser.activeTabID == tab.id
                HStack(spacing: 8) {
                    Text(engine?.state.title.isEmpty == false ? engine!.state.title :
                         (tab.title ?? engine?.state.url?.host() ?? "New Tab"))
                        .font(.caption.weight(focused ? .semibold : .regular)).lineLimit(1)
                    Spacer()
                    if hovering {
                        HoverIconButton(symbol: "rectangle.split.2x1.slash", help: "Separate", size: 20) {
                            withMotion(.standard) {
                                browser.split = nil
                                browser.focusPane(tab.id)
                            }
                        }
                        HoverIconButton(symbol: "xmark", help: "Close", size: 20) { browser.close(tab) }
                    }
                }
                .padding(.horizontal, 10).frame(height: 26)
                .background(.primary.opacity(focused ? 0.1 : 0.02)) // The DMG's clearest focus cue.
                .contentShape(Rectangle())
                .onTapGesture { browser.focusPane(tab.id) }
                .onHover { hovering = $0 }
            }
            if let adapter = engine?.adapter as? ChromiumEnginePageAdapter, adapter.responsiveVisible {
                ChromiumResponsiveBar(adapter: adapter)
            }
            if browser.findVisible, browser.activeTabID == tab.id,
               let adapter = engine?.adapter as? ChromiumEnginePageAdapter {
                ChromiumFindBar(adapter: adapter) { browser.findVisible = false }
            }
            if let failure {
                ContentUnavailableView {
                    Label(PageFailureKind.unreachable.title, systemImage: PageFailureKind.unreachable.symbol)
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { open(retry: true) }.buttonStyle(.glass)
                }
            } else if let engine, let adapter = engine.adapter as? ChromiumEnginePageAdapter {
                ChromiumPageView(adapter: adapter)
                    .modifier(ChromiumViewportLayout(viewport: adapter.appliedViewport))
                    .overlay {
                        // The tab's last look, only until its page first draws here (a restore or relaunch). Later
                        // loads keep the live page, which Chromium holds until the new one paints.
                        if !adapter.hasDrawn, surfaceDocument == nil || revealedSurface != surfaceDocument,
                           let preview = browser.chromiumPreview(for: tab.id, url: engine.state.url ?? tab.url) {
                            GeometryReader { geometry in
                                Image(nsImage: preview).resizable().scaledToFit()
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .background(.background)
                            }
                            .contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
                        }
                    }
                    .overlay {
                        // The saved page, once it has drawn, over the image and the live page reloading underneath.
                        if let snapshot = browser.chromiumSnapshots[tab.id]?.page {
                            ChromiumPageView(adapter: snapshot)
                                .opacity(snapshot.state.isLoading ? 0 : 1)
                                .transition(reduceMotion ? .identity : .opacity)
                        }
                    }
                    .overlay {
                        if adapter.state.loadFailure != nil || adapter.state.lifecycle == .crashed {
                            ChromiumLoadFailureView(adapter: adapter)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let host = waitingHost, host == adapter.state.pendingHost, adapter.state.awaitingPaint {
                            ChromiumWaitingLine(host: host)
                        }
                    }
            } else if let preview = browser.chromiumPreview(for: tab.id, url: tab.url) {
                // The page is being created: keep the tab's last look rather than flash a spinner.
                Image(nsImage: preview).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: tab.id) { open() }
        .task(id: offlineFailure) {
            guard let expected = offlineFailure,
                  let adapter = engine?.adapter as? ChromiumEnginePageAdapter else { return }
            if recoveryDocument?.page != expected.page || recoveryDocument?.navigation != expected.navigation {
                attemptedOfflineURLs.removeAll()
                recoveryDocument = expected
            }
            guard !attemptedOfflineURLs.contains(expected.url) else { return }
            for await path in NWPathMonitor() {
                guard !Task.isCancelled, offlineFailure == expected,
                      adapter.state.lifecycle == .active else { return }
                guard path.status == .satisfied else { continue }
                guard !attemptedOfflineURLs.contains(expected.url) else { return }
                attemptedOfflineURLs.insert(expected.url)
                do {
                    if let url = expected.url { try adapter.navigate(to: url) }
                    else { try adapter.reload() }
                } catch {
                    // Keep the failure overlay and its manual retry available.
                }
                return
            }
        }
        .task(id: tab.id) { await browser.restoreChromiumPreview(tabID: tab.id, url: tab.url) }
        .task(id: awaitedHost) {
            waitingHost = nil
            guard let host = awaitedHost else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { waitingHost = host }
        }
        .task(id: loadingPage) {
            // A new page reports its first load a moment after it opens: its saved page goes up then, once
            // (`showChromiumSnapshot` keeps it to that load).
            guard let page = loadingPage, let adapter = engine?.adapter as? ChromiumEnginePageAdapter,
                  adapter.handle == page else { return }
            await browser.showChromiumSnapshot(for: tab, live: adapter)
        }
        .task(id: surfaceDocument) {
            guard let expected = surfaceDocument,
                  let adapter = engine?.adapter as? ChromiumEnginePageAdapter,
                  let url = adapter.state.url else { return }
            let navigation = adapter.state.navigationID
            do {
                let size = previewPixelSize
                let data = try await adapter.captureVisible(maxWidth: size.width, maxHeight: size.height)
                guard !Task.isCancelled, surfaceDocument == expected else { return }
                _ = browser.cacheChromiumPreview(data, tabID: tab.id, adapter: adapter,
                                                url: url, navigation: navigation)
                revealedSurface = expected
            } catch {
                guard !Task.isCancelled, surfaceDocument == expected else { return }
                revealedSurface = expected
            }
            adapter.markDrawn()
            await browser.handOverChromiumSnapshot(tab.id, to: adapter)
        }
    }

    private var offlineFailure: OfflineFailure? {
        guard let adapter = engine?.adapter as? ChromiumEnginePageAdapter,
              adapter.state.lifecycle == .active, !adapter.state.isLoading,
              let failure = adapter.state.loadFailure, failure.code == -106 else { return nil }
        return OfflineFailure(page: adapter.handle, navigation: adapter.state.navigationID, url: failure.url)
    }

    /// The window at its backing scale, within the capture's limits, so a restored tab's saved look is as sharp as
    /// the live page rather than a smaller image stretched across the pane.
    private var previewPixelSize: (width: Int, height: Int) {
        let scale = browser.window?.backingScaleFactor ?? 2
        let points = browser.window?.contentLayoutRect.size ?? CGSize(width: 1024, height: 768)
        let width = max(points.width * scale, 1), height = max(points.height * scale, 1)
        let limit = ChromiumEnginePageAdapter.captureLimit
        let fit = min(1, Double(limit.side) / width, Double(limit.side) / height,
                      (Double(limit.pixels) / (width * height)).squareRoot())
        return (Int(width * fit), Int(height * fit))
    }

    /// The site this tab's next page waits on, while the old page still shows.
    private var awaitedHost: String? {
        guard let adapter = engine?.adapter as? ChromiumEnginePageAdapter, adapter.state.awaitingPaint else { return nil }
        return adapter.state.pendingHost
    }

    /// This tab's page while it loads.
    private var loadingPage: BoazHostPage? {
        guard let adapter = engine?.adapter as? ChromiumEnginePageAdapter, adapter.state.isLoading else { return nil }
        return adapter.handle
    }

    private var surfaceDocument: String? {
        guard let adapter = engine?.adapter as? ChromiumEnginePageAdapter,
              adapter.state.lifecycle == .active, !adapter.state.isLoading,
              adapter.state.loadFailure == nil, let url = adapter.state.url else { return nil }
        return "\(adapter.handle):\(adapter.state.navigationID):\(adapter.viewGeneration):\(url.absoluteString)"
    }

    private func open(retry: Bool = false) {
        failure = nil
        do {
            let page = try (retry ? browser.retryEngineRouting(for: tab) : browser.enginePage(for: tab))
            guard page.adapter is ChromiumEnginePageAdapter else { throw EnginePageError.incompatibleBridge }
            engine = page
        } catch {
            engine = nil
            failure = "This page could not open: \(error.localizedDescription)"
        }
    }
}

/// Chrome's status line for a slow site: after a second without the new page painting, which site Boaz is waiting on.
/// It sits on the old page, which stays readable, and goes the moment the new page paints.
private struct ChromiumWaitingLine: View {
    let host: String

    var body: some View {
        Text("Waiting for \(host)…")
            .font(.caption).monospacedDigit().lineLimit(1).truncationMode(.middle)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            // Opaque, not a material: nothing blurs the page. Inset so the chip's corner is concentric with the pane's.
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: Radius.icon, style: .continuous))
            .padding(Radius.card - Radius.icon)
            .allowsHitTesting(false)
    }
}
#endif

/// One tab's live page. In split view it gets a slim header that focuses the pane when clicked.
private struct WebKitTabPane: View {
    @Environment(BrowserState.self) private var browser
    let tab: SidebarItem
    let inSplit: Bool
    let page: WebPage
    @State private var retriedOnItsOwn = false
    /// While the quiet retry is pending, the failure isn't shown.
    @State private var retrying = false
    /// The room the page has in Responsive Design Mode.
    @State private var stage = CGSize.zero

    private var failure: LoadFailure? {
        get { browser.loadFailures[tab.id] }
        nonmutating set { browser.loadFailures[tab.id] = newValue }
    }

    var body: some View {
        let devTools = browser.devTools[tab.id]
        let scale = devTools.responsive?.size.map {
            max(0.1, min(1, (stage.width - 24) / $0.width, (stage.height - 24) / $0.height))
        } ?? 1
        VStack(spacing: 0) {
            if inSplit { PaneHeader(tab: tab, page: page) }
            if let viewport = devTools.responsive {
                ResponsiveBar(tabID: tab.id, viewport: viewport, stage: stage, scale: scale)
            }
            WebView(page)
                .webViewBackForwardNavigationGestures(.enabled)
                .webViewMagnificationGestures(.enabled)
                // The system find bar: match count, ⌘G and ⇧⌘G.
                .findNavigator(isPresented: Binding {
                    browser.findVisible && browser.activeTabID == tab.id
                } set: { browser.findVisible = $0 })
                .overlay { PasswordSuggestions(tabID: tab.id, page: page) }
                .overlay(alignment: .top) { SavePasswordPrompt(tabID: tab.id) }
                .animation(.smooth(duration: 0.25), value: PasswordAutofill.shared.offer)
                .overlay { if let failure, !retrying { LoadFailureView(failure: failure, page: page) } }
                .overlay(alignment: .top) { LoadingGlow(progress: page.estimatedProgress, isLoading: page.isLoading, height: 2.5) }
                .deviceViewport(devTools.responsive, scale: scale, appearance: devTools.appearance, stage: $stage)
            if browser.devTools.consoleVisible && browser.activeTabID == tab.id { ConsolePanel(tabID: tab.id, page: page) }
        }
        .task(id: ObjectIdentifier(page)) { await track(page) }
        // A load that failed for want of a connection loads again once there is one, when Boaz comes forward and
        // when the Mac wakes. The monitor reports the current path first, so a tab shown later retries too.
        .task(id: ObjectIdentifier(page)) {
            for await path in NWPathMonitor() where path.status == .satisfied { retryIfPassing(on: page) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            retryIfPassing(on: page)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            retryIfPassing(on: page)
        }
        .onChange(of: page.url) { browser.didChangeURL(tab.id) }
        .onChange(of: page.title) { browser.didChangeTitle(tab.id) }
        .onChange(of: page.isLoading) { browser.pageDidFinishLoading(page: page) }
        // A first load can settle before `track` subscribes.
        .onChange(of: page.isLoading) { browser.didChangeURL(tab.id) }
    }

    /// The page's only `navigations` subscriber. A failed load ends the sequence with an error, so it
    /// resubscribes rather than stopping for the life of the tab. A failure from before it subscribed (the tab's first
    /// load, see `BrowserState.makePage`) stays until the next load starts.
    private func track(_ page: WebPage) async {
        var requested: URL?
        while !Task.isCancelled {
            do {
                for try await event in page.navigations {
                    switch event {
                    case .startedProvisionalNavigation:
                        failure = nil
                        requested = page.url
                    case .receivedServerRedirect:
                        requested = page.url
                    case .committed, .finished:
                        if event == .finished { retriedOnItsOwn = false }
                        if event == .committed, let blocked = LoadFailure(blocked: requested, committed: page.url) {
                            failure = blocked
                        }
                        if event == .committed {
                            requested = nil
                            browser.didCommitLoad(tab.id)
                        }
                        // The address the page settled on, which `didChangeURL` skips while a load is in flight.
                        browser.didChangeURL(tab.id, committed: true)
                        if PageZoom.level(for: page.url, isPrivate: browser.isIncognito) != 1 {
                            PageZoom.apply(to: page, isPrivate: browser.isIncognito)
                        }
                        browser.devToolsDidLoad(tab.id)
                    default: break
                    }
                }
                return
            } catch WebPage.NavigationError.pageClosed {
                return
            } catch {
                failure = LoadFailure(error)
                if case WebPage.NavigationError.webContentProcessTerminated = error {
                    PictureInPicture.controller(of: page)?.pageDidReset()
                    browser.pageDidTerminate(tab.id)
                }
                // The network often comes back a moment after a wake or a Wi-Fi change: one quiet retry first.
                if failure?.passes == true, !retriedOnItsOwn {
                    retriedOnItsOwn = true
                    retrying = true
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        retrying = false
                        retryIfPassing(on: page)
                    }
                }
                // Never spin if resubscribing fails straight away.
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func retryIfPassing(on page: WebPage) {
        guard let failure, failure.passes else { return }
        self.failure = nil
        if let url = failure.url { _ = page.load(URLRequest(url: url)) } else { _ = page.reload(tabURL: tab.url) }
    }
}

/// Why a page didn't load, and what to load to retry it.
struct LoadFailure {
    let message: String
    let url: URL?
    var kind = PageFailureKind.unreachable
    /// Whether it may well load on its own later: the connection was down or dropped, or the page's process ended.
    var passes = false

    /// Nil for loads that were stopped on purpose (a new navigation, a download, a link routed elsewhere).
    init?(_ error: Error) {
        var underlying = error
        if case WebPage.NavigationError.failedProvisionalNavigation(let inner) = error { underlying = inner }
        let nsError = underlying as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return nil }
        // WebKitErrorFrameLoadInterruptedByPolicyChange and WebKitErrorPlugInWillHandleLoad.
        if nsError.domain == "WebKitErrorDomain" && [102, 204].contains(nsError.code) { return nil }
        var kind = PageFailureKind(nsError)
        if case WebPage.NavigationError.webContentProcessTerminated = error { kind = .crashed }
        self.kind = kind
        message = switch error {
        case WebPage.NavigationError.webContentProcessTerminated: "Reload the page to continue."
        case WebPage.NavigationError.invalidURL: "The address isn't valid."
        case _ where kind == .offline: "Check your connection. The page loads again on its own when you're back online."
        default: nsError.localizedDescription
        }
        url = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        if case WebPage.NavigationError.webContentProcessTerminated = error { passes = true } else {
            passes = nsError.domain == NSURLErrorDomain && [
                NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorDataNotAllowed, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
            ].contains(nsError.code)
        }
    }

    /// Waits out one load: why it failed, or nil once it commits a page.
    static func of(_ load: some AsyncSequence<WebPage.NavigationEvent, any Error>, page: WebPage,
                   url: URL) async -> LoadFailure? {
        do {
            for try await event in load where event == .committed {
                return LoadFailure(blocked: url, committed: page.url)
            }
            return nil
        } catch {
            return LoadFailure(error)
        }
    }

    /// WebKit refuses some ports (1, 9, 25 and so on) without any navigation error: it commits about:blank instead.
    init?(blocked requested: URL?, committed: URL?) {
        guard committed?.absoluteString == "about:blank", let requested, requested.scheme?.hasPrefix("http") == true
        else { return nil }
        message = "Boaz couldn't open this address."
        url = requested
    }
}

private struct LoadFailureView: View {
    let failure: LoadFailure
    let page: WebPage

    var body: some View {
        ContentUnavailableView {
            Label(failure.kind.title, systemImage: failure.kind.symbol)
        } description: {
            Text(failure.message)
        } actions: {
            Button("Try Again") {
                if let url = failure.url { _ = page.load(URLRequest(url: url)) } else { _ = page.reload() }
            }
            .buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct PaneHeader: View {
    @Environment(BrowserState.self) private var browser
    let tab: SidebarItem
    let page: WebPage
    @State private var hovering = false

    var body: some View {
        let focused = browser.activeTabID == tab.id
        HStack(spacing: 8) {
            Text(page.title.isEmpty ? (tab.title ?? page.url?.host() ?? "New Tab") : page.title)
                .font(.caption.weight(focused ? .semibold : .regular))
                .lineLimit(1)
            Spacer()
            if hovering {
                HoverIconButton(symbol: "rectangle.split.2x1.slash", help: "Separate", size: 20) {
                    withMotion(.standard) { browser.split = nil; browser.focusPane(tab.id) }
                }
                HoverIconButton(symbol: "xmark", help: "Close", size: 20) { browser.close(tab) }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.primary.opacity(focused ? 0.06 : 0.02))
        .contentShape(Rectangle())
        .onTapGesture { browser.focusPane(tab.id) }
        .onHover { hovering = $0 }
    }
}

/// Quick Window: a small window for links opened from other apps, promotable to a full tab.
struct QuickWindow: View {
    @Environment(MacModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let url: URL?
    @State private var page: WebPage?
    /// The profile whose data store the page uses; deleting that profile closes the window.
    @State private var profileID: String?
    @State private var failure: LoadFailure?
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer().frame(width: 64)
                if let page, page.url != nil {
                    Image(systemName: page.url?.scheme == "https" && page.serverTrust != nil ? "lock.fill" : "globe")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(page.title.isEmpty ? (page.url?.host() ?? "") : page.title)
                        .font(.callout.weight(.medium)).lineLimit(1)
                } else {
                    TextField("Search or enter address", text: $address)
                        .textFieldStyle(.plain)
                        .focused($addressFocused)
                        .onSubmit(go)
                }
                Spacer()
                Button {
                    if let current = page?.url ?? url {
                        model.openInMainWindow(current, title: page?.title, spaceID: model.routedSpace(for: current)?.id)
                    }
                    dismiss()
                } label: {
                    Label("Open in Boaz", systemImage: "arrow.up.forward.app")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.white.opacity(0.35), in: .capsule)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o")
                .disabled(page?.url == nil)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
            Group {
                if let page {
                    WebView(page)
                        .overlay { if let failure { LoadFailureView(failure: failure, page: page) } }
                        .overlay(alignment: .top) { LoadingGlow(progress: page.estimatedProgress, isLoading: page.isLoading, height: 2.5) }
                } else {
                    Color(nsColor: .textBackgroundColor)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.row, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
            .padding([.horizontal, .bottom], 6)
        }
        .background(LinearGradient(colors: [Theme.peach.opacity(0.55), Theme.electric.opacity(0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .ignoresSafeArea()
        .frame(minWidth: 420, minHeight: 320)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.quickWindow")
        .onAppear {
            guard page == nil else { return }
            if let url { start(url) } else { addressFocused = true }
        }
        .onChange(of: model.sidebar.profiles.map(\.id)) { _, ids in
            guard let profileID, !ids.contains(profileID) else { return }
            page = nil
            dismiss()
        }
        .task(id: page.map(ObjectIdentifier.init)) {
            guard let page else { return }
            // As a tab's pane does: a failed load ends the sequence, so it resubscribes.
            while !Task.isCancelled {
                do {
                    for try await event in page.navigations where event == .startedProvisionalNavigation {
                        failure = nil
                    }
                    return
                } catch WebPage.NavigationError.pageClosed {
                    return
                } catch {
                    failure = LoadFailure(error)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
    }

    private func go() {
        guard let url = SearchInput.url(for: address, searchTemplate: Preferences.searchEngine.template,
                                       schemes: SearchInput.typedSchemes) else { return }
        start(url)
    }

    private func start(_ url: URL) {
        let holder = LittleRouter.Holder()
        var configuration = WebPage.Configuration()
        let ruleProfileID = model.routedSpace(for: url)?.profileID
        let profile = ruleProfileID.flatMap { id in model.sidebar.profiles.first { $0.id == id } }
            ?? model.sidebar.profiles.first(where: \.isDefault) ?? model.sidebar.profiles.first
        if let profile {
            configuration.websiteDataStore = model.dataStore(for: profile.id)
            profileID = profile.id
        }
        holder.store = configuration.websiteDataStore
        model.applyContentBlocking(to: &configuration)
        let page = WebPage(configuration: configuration, navigationDecider: LittleRouter(holder: holder),
                           dialogPresenter: MacDialogs())
        holder.page = page
        page.isInspectable = true
        // A page that never loads has no address of its own, so the field keeps the one asked for.
        address = url.absoluteString
        failure = nil
        model.load(url, in: page, configuration: configuration) { failure = $0 }
        self.page = page
    }
}

/// A Quick Window keeps "new window" links in the same small window.
private struct LittleRouter: WebPage.NavigationDeciding {
    final class Holder { weak var page: WebPage?; var store: WKWebsiteDataStore = .default() }
    let holder: Holder

    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload, let url = action.request.url {
            PageDownloads.start(url, store: holder.store)
            return .cancel
        }
        if action.target == nil, let url = action.request.url {
            if LinkDownloadMenu.takeRequest() { PageDownloads.start(url, store: holder.store) } else {
                holder.page?.load(URLRequest(url: url))
            }
            return .cancel
        }
        return .allow
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        guard PageDownloads.shouldDownload(response), let url = response.response.url else { return .allow }
        PageDownloads.start(url, store: holder.store)
        return .cancel
    }
}
