import Accessibility
import AppKit
import BoazKit
import OSLog
import SwiftUI
import SystemConfiguration
import WebKit

/// App-wide state shared by every window: the store, the live sidebar snapshot, archive/undo and shortcuts.
/// Per-window state (current space, open pages, split, peek) lives in `BrowserState`.
@Observable
final class MacModel {
    static let shared: MacModel = {
        // Before the model reads a persisted default (the windows to reopen are read as it's made).
        UITestMode.resetDefaultsIfNeeded()
        return MacModel()
    }()
    private static let log = Logger(subsystem: "com.chenkahana.boaz", category: "app")
    /// Data store identifiers of deleted profiles whose site data WebKit hasn't removed yet.
    private static let pendingSiteDataKey = "pendingSiteDataRemovals"
    /// An unsigned debug build (`make mac`) runs outside the sandbox, where the installed Boaz keeps its library, so it
    /// keeps its own instead.
    private static var debugStoreDirectory: URL? {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil else { return nil }
        return URL.applicationSupportDirectory.appending(path: "com.chenkahana.boaz.debug", directoryHint: .isDirectory)
        #else
        return nil
        #endif
    }

    struct Toast: Equatable {
        var id = UUID()
        var message: String
        var canUndo = false
        /// A named button besides Undo ("Open in Personal").
        var action: Action?
        /// Where a toast belongs: one window, showing one Space. Nil keeps it global, as before.
        var scope: Scope?

        struct Scope: Equatable {
            let browser: ObjectIdentifier
            let space: String?
        }

        struct Action: Equatable {
            let title: String
            let perform: () -> Void
            static func == (a: Action, b: Action) -> Bool { a.title == b.title }
        }
    }

    var sidebar = Sidebar()
    @ObservationIgnored private var unsaved = UnsavedItems()
    var loadError: String?
    var toast: Toast?
    /// Site rules, in list order (`SpaceRoute`, synced). See `SpaceHostRules.swift`.
    var spaceRoutes: [SpaceRoute] = []
    /// Each space's "Show the full address" pattern, by space id (this Mac only). See `SpaceFullAddress.swift`.
    var fullAddressPatterns = UserDefaults.standard.dictionary(forKey: SpaceFullAddress.key) as? [String: String] ?? [:]
    /// Tabs the user placed in a space by hand, which rules leave alone (this Mac only).
    @ObservationIgnored var tabSpaceOverrides: Set<String> = []
    /// Links from other apps wait for the rules, so a launch from a link routes like any other.
    @ObservationIgnored private var routesLoaded = false
    static let routesLog = Logger(subsystem: "com.chenkahana.boaz", category: "routing")
    let keyBindings = KeyBindings()
    /// This Mac, in the device list: the sidebar's Today shows only the tabs opened here (see `SidebarItem.deviceID`).
    let deviceID = Device.localID(in: .standard)

    @ObservationIgnored private(set) var store: BoazStore?
    /// iCloud sync with the user's other devices (a picked folder only when iCloud isn't available).
    @ObservationIgnored private(set) var sync: LibrarySync?
    @ObservationIgnored private var pushSyncPending = false
    @ObservationIgnored private var pushSyncTask: Task<Void, Never>?
    @ObservationIgnored weak var lastActiveBrowser: BrowserState?
    @ObservationIgnored private var nativeOpenTab: ((String) -> Void)?
    @ObservationIgnored private var openWindowAction: ((String, URL?) -> Void)?
    @ObservationIgnored private var usesNativeOpenWindow = false
    @ObservationIgnored private var pendingExternalURLs: [URL] = []
    @ObservationIgnored private var openingExternalURLs = false
    /// A URL waiting for the next main window to appear ("Open in Boaz" from a Quick Window with no window open).
    @ObservationIgnored var pendingMainURL: URL?
    /// The address each tab's current page was recorded at in history, which its later titles name (`didCommitLoad`).
    @ObservationIgnored private var visitURLs: [String: URL] = [:]
    /// A tab the next main window should show ("Open in New Window").
    @ObservationIgnored var pendingMainTabID: String?
    /// Each entry is one undoable close: a single tab, or every tab from one Clear.
    @ObservationIgnored private var closedTabs: [(batch: UUID?, tabs: [(tab: SidebarItem, archiveID: String?)])] = []
    @ObservationIgnored private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    /// `nil` until compiled. Pages made before then (the tabs reopened at launch) hold their first load until they
    /// have the lists, so no page loads with its ads.
    @ObservationIgnored private var contentBlockLists: [WKContentRuleList]?
    @ObservationIgnored private var awaitingBlockLists: [(controller: WKUserContentController, load: () -> Void)] = []
    @ObservationIgnored private var started = false
    /// First launch: the first main window to appear shows the setup flow.
    @ObservationIgnored var needsOnboarding = false
    /// The stale-tab sweep waits until the restored windows have their tabs back, which keeps those tabs out of it.
    @ObservationIgnored private var holdsSweeps = true
    @ObservationIgnored private var restoringWindows = 0
    @ObservationIgnored private var browsers: [WeakBrowser] = []
    /// Where each tab's page was last read, which a page loaded again goes back to (`PageState`). Incognito windows
    /// keep their own, in memory.
    @ObservationIgnored let pageStates = PageState.Store.saved()
    @ObservationIgnored private var windowsToRestore = SavedWindow.load()
    @ObservationIgnored private var openedRestoredWindows = false
    /// Set once the app has agreed to quit, so the windows closing on the way out don't count as closed by hand.
    @ObservationIgnored var isQuitting = false

    init() {
        Preferences.registerDefaults()
    }

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        // Compiling EasyList the first time takes a few seconds; the library loads meanwhile.
        Task {
            let lists = await ContentBlocking.compiledLists()
            contentBlockLists = lists
            for page in awaitingBlockLists { lists.forEach(page.controller.add); page.load() }
            awaitingBlockLists = []
        }
        let store: BoazStore
        do {
            #if BOAZ_CHROMIUM
            store = try BoazStore.onDisk(applicationSupportDirectory: UITestMode.storeDirectory ?? ChromiumLegacyStore.applicationSupportDirectory())
            #else
            store = try BoazStore.onDisk(applicationSupportDirectory: UITestMode.storeDirectory ?? Self.debugStoreDirectory)
            #endif
            self.store = store
            // Before the first sync: a server deletion of this Mac's own entry forgets the page here.
            store.setLocalDeviceID(deviceID)
            if UITestMode.isActive {
                // UI tests: a fresh, local-only store seeded from the fixture; no CloudKit sync, no background loops.
                try await UITestFixtures.seedIfNeeded(store, deviceID: deviceID)
                needsOnboarding = Onboarding.shouldShow(store)
            } else {
                let sync = LibrarySync(store: store)
                self.sync = sync
                // A device joining an existing library gets it from there; a lone device starts with a Personal space.
                var askedEarly = false
                if try store.isEmpty() {
                    // Welcome goes up at once; the library (joined or starter) lands behind it.
                    needsOnboarding = Onboarding.shouldShow(store)
                    askedEarly = true
                    await sync.start()
                }
                try StarterLibrary.seedIfEmpty(store)
                if !askedEarly { needsOnboarding = Onboarding.shouldShow(store) }
                Task { await sync.start() }
                drainPushSync()
                registerDevice()
                Task { await archiveLoop() }
                Task { await fetchLoop(sync) }
                NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                       queue: .main) { _ in
                    MainActor.assumeIsolated {
                        MacModel.shared.archiveStaleTabs()
                        MacModel.shared.registerDevice()
                        Task { await sync.syncNow() }
                    }
                }
                NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: nil,
                                                       queue: .main) { _ in
                    MainActor.assumeIsolated { MacModel.shared.openBrowsers.forEach { $0.rememberPagesInView() } }
                }
            }
        } catch {
            // A broken fixture must fail the run loudly, not show an empty library that still "passes".
            if UITestMode.isActive { fatalError("UI test store setup failed: \(error)") }
            loadError = String(describing: error)
            // No library, so no rules: links from other apps open in Quick Windows, as before.
            routesLoaded = true
            drainPendingExternalURLs()
            return
        }
        migrateLegacySpaceHostRules(store)
        spaceRoutes = (try? store.spaceRoutes()) ?? []
        try? store.pruneTabSpaceOverrides()
        tabSpaceOverrides = (try? store.tabSpaceOverrides()) ?? []
        routesLoaded = true
        Task { await observeSpaceRoutes(store) }
        drainPendingExternalURLs()
        // Not tied to the window whose task started the app: closing that window would stop the sidebar following
        // the library, and a new space wouldn't show until relaunch.
        Task { await observeSidebar(store) }
        LiveFolderRefresher.shared.start(self)
        PinnedTabNamer.shared.start(self)
        PageMemoryCapture.shared.start(self)
        #if BOAZ_CHROMIUM
        if !UITestMode.isActive { Task { await observeEngineRules(store) } }
        #endif
    }

    /// Counts the library's copies shown, so a slower read of it never replaces a newer one.
    @ObservationIgnored private var snapshots = 0
    /// The read after the latest failed save.
    @ObservationIgnored private var recovery: Task<Void, Never>?

    /// Follows the library for the life of the app. Any database error ends an observation, so it starts again,
    /// backing off while the errors persist.
    private func observeSidebar(_ store: BoazStore) async {
        var failures = 0
        var loaded = false
        while !Task.isCancelled {
            do {
                for try await snapshot in store.sidebarUpdates() {
                    PerformanceSignposts.untilDrawn("LibraryUpdate")
                    BurstStages.begin("LibraryCopyShown")
                    defer { BurstStages.end() }
                    failures = 0
                    snapshots += 1
                    let removed = sidebar.profiles.filter { old in
                        !snapshot.profiles.contains { $0.id == old.id || $0.dataStoreID == old.dataStoreID }
                    }
                    let removedIDs = Set(removed.map(\.id))
                    // Read before the snapshot: a profile deleted on another device arrives without its tabs.
                    let removedTabs = sidebar.items.filter { removedIDs.contains($0.profileID) }.map(\.id)
                    let current = unsaved.applied(to: snapshot)
                    // Every change comes back as a snapshot: one already on screen must not redraw the window.
                    if !current.shows(sidebar) { sidebar = current }
                    pageStates.prune(keeping: Set(current.items.map(\.id)))
                    if !removed.isEmpty { closePages(of: removedIDs, tabIDs: removedTabs) }
                    removeSiteData(removed.map(\.dataStoreID))
                    guard !loaded else { continue }
                    loaded = true
                    // What an earlier run couldn't remove, unless sync has since brought its profile back.
                    let live = Set(snapshot.profiles.map(\.dataStoreID))
                    removeSiteData((UserDefaults.standard.stringArray(forKey: Self.pendingSiteDataKey) ?? [])
                        .compactMap(UUID.init).filter { !live.contains($0) })
                    #if !BOAZ_CHROMIUM
                    Extensions.shared.loadInstalled()
                    #endif
                    // A launch without a main window (a link to a Quick Window) has nothing to restore.
                    Task {
                        try? await Task.sleep(for: .seconds(10))
                        releaseSweeps()
                    }
                }
                return
            } catch {
                failures += 1
                // Windows waiting for a library that never loaded stop waiting.
                if sidebar.spaces.isEmpty { loadError = String(describing: error) }
                try? await Task.sleep(for: .seconds(min(1 << min(failures, 5), 30)))
            }
        }
    }

    #if BOAZ_CHROMIUM
    private func observeEngineRules(_ store: BoazStore) async {
        var failures = 0
        while !Task.isCancelled {
            do {
                for try await _ in store.siteEngineRuleUpdates() {
                    failures = 0
                    ChromiumEnginePreferences.rulesDidChange()
                }
                return
            } catch {
                failures += 1
                try? await Task.sleep(for: .seconds(min(1 << min(failures, 5), 30)))
            }
        }
    }
    #endif

    private func archiveLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30 * 60))
            archiveStaleTabs()
        }
    }

    /// When Ask opens, in the background: what other devices changed since the last check (at most every 15 seconds), with
    /// the iPhone's new page summaries copied into page memory, so a page just read on the iPhone is found. The
    /// sync can also catch up on a push or the polling fallback below.
    func startAskCatchUp() {
        guard let sync, Date.now.timeIntervalSince(lastAskCatchUp) > 15 else { return }
        lastAskCatchUp = .now
        askCatchingUp = true
        Task {
            await sync.syncNow()
            await PageMemoryCapture.shared.ingest()
            askCatchingUp = false
        }
    }

    /// The catch-up (`startAskCatchUp`), waited for at most `askCatchUpWait`: a slow or offline network never holds an
    /// answer longer. Ask mode opening starts it, so by the time a question is asked it has usually finished.
    func catchUpForAsk() async {
        startAskCatchUp()
        let deadline = ContinuousClock.now + Self.askCatchUpWait
        while askCatchingUp, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    static let askCatchUpWait = Duration.seconds(1)
    @ObservationIgnored private var lastAskCatchUp = Date.distantPast
    @ObservationIgnored private var askCatchingUp = false

    /// Coalesce push bursts and keep one pending if AppKit delivers a push before the library is open.
    func requestPushSync() {
        guard !UITestMode.isActive, !isQuitting else { return }
        pushSyncPending = true
        drainPushSync()
    }

    private func drainPushSync() {
        guard pushSyncPending, pushSyncTask == nil, let sync else { return }
        pushSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { pushSyncTask = nil }
            while pushSyncPending, !isQuitting, !Task.isCancelled {
                pushSyncPending = false
                await sync.syncNow()
            }
        }
    }

    /// CloudKit pushes can go missing, and a Mac browser can stay frontmost for hours, so the app checks for
    /// changes from other devices every couple of minutes while it's in use, or every ten in Low Power Mode.
    private func fetchLoop(_ sync: LibrarySync) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(ProcessInfo.processInfo.isLowPowerModeEnabled ? 600 : 120))
            if NSApplication.shared.isActive { await sync.syncNow() }
        }
    }

    /// Moves Today tabs untouched for the chosen interval into the archive (same setting as iOS).
    func archiveStaleTabs() {
        let interval = Preferences.archiveAfter
        guard interval != .never, !holdsSweeps, let store else { return }
        Task {
            do {
                let count = try await store.archiveStaleTabs(olderThan: TimeInterval(interval.rawValue), onDevice: deviceID)
                if count > 0 { showToast(String(inflecting: "Archived ^[\(count) inactive tab](inflect: true)")) }
            } catch {
                showError("Couldn't archive these tabs. Try again.", error)
            }
        }
    }

    /// A main window waiting for the library to restore its tab. Windows restored together all wait for it, so
    /// the sweep runs once none is left (a turn later, for one whose task hasn't started yet).
    func beginRestoring() { restoringWindows += 1 }

    func endRestoring() {
        restoringWindows -= 1
        Task {
            await Task.yield()
            // Restored windows still opening haven't begun restoring yet.
            if restoringWindows == 0 && windowsToRestore.isEmpty { releaseSweeps() }
        }
    }

    /// Lets the stale-tab sweep run, once the main windows have restored their tabs (or there was none to restore).
    private func releaseSweeps() {
        guard holdsSweeps else { return }
        holdsSweeps = false
        archiveStaleTabs()
    }

    /// Refreshes this Mac's name and last-seen time, so the iPhone can say which Mac a tab is open on.
    func registerDevice() {
        guard let store else { return }
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        Task { try? await store.registerDevice(id: deviceID, name: name, platform: .macOS) }
    }

    // MARK: Windows

    func registerOpenWindow(_ action: OpenWindowAction) {
        guard !usesNativeOpenWindow else { return }
        openWindowAction = { id, url in
            if let url { action(id: id, value: url) } else { action(id: id) }
        }
        drainPendingExternalURLs()
    }

    func registerNativeOpenWindow(_ action: @escaping (String, URL?) -> Void,
                                  openTab: ((String) -> Void)? = nil) {
        usesNativeOpenWindow = true
        nativeOpenTab = openTab
        openWindowAction = action
        drainPendingExternalURLs()
    }

    /// Links from other apps open once none has come for this long, or after the limit while they keep coming.
    private static let linkBurstPause = Duration.milliseconds(50)
    private static let linkBurstLimit = Duration.seconds(1)

    private func drainPendingExternalURLs() {
        guard !pendingExternalURLs.isEmpty, openWindowAction != nil, routesLoaded, !openingExternalURLs else { return }
        openingExternalURLs = true
        // Outside the view or menu update that registered the action, and once every link of a burst is here: the
        // system hands them over one by one, and the window redraws and loads a page for each part shown on its own.
        Task {
            // One burst at a time: links that come while it opens wait for the next.
            while !pendingExternalURLs.isEmpty {
                let deadline = ContinuousClock.now + Self.linkBurstLimit
                var held: Int
                // Benchmark only: `-BoazLinksAtOnce YES` opens what is there, as 0.5.31 does.
                if !UserDefaults.standard.bool(forKey: "BoazLinksAtOnce") { repeat {
                    held = pendingExternalURLs.count
                    try? await Task.sleep(for: Self.linkBurstPause)
                } while pendingExternalURLs.count > held && ContinuousClock.now < deadline }
                let pending = pendingExternalURLs
                pendingExternalURLs = []
                await openPending(pending)
            }
            openingExternalURLs = false
        }
    }

    /// Links from other apps open in a Quick Window, or, when a site rule matches, in the rule's space of the main
    /// window (`openRouted`). Chromium also opens local files, as Chrome does: HTML files Boaz is the viewer for, and
    /// the sign-in pages VPN clients such as GlobalProtect write to disk.
    func openExternal(_ urls: [URL]) {
        pendingExternalURLs += urls.filter { url in
            #if BOAZ_CHROMIUM
            if url.isFileURL { return true }
            #endif
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host() != nil
        }
        drainPendingExternalURLs()
    }

    private func openPending(_ urls: [URL]) async {
        guard let openWindowAction else { return }
        var routed: [(url: URL, space: Space)] = []
        for url in urls {
            if !url.isFileURL, let space = routedSpace(for: url) { routed.append((url, space)) }
            else { openWindowAction("little", url) }
        }
        if !routed.isEmpty { await openRouted(routed) }
    }

    /// Opens a URL as a Today tab in the most recent main window, creating one if needed. `spaceID` (a site
    /// rule's space, computed by the caller) puts the tab there and shows it instead of the current space.
    func openInMainWindow(_ url: URL, title: String? = nil, spaceID: String? = nil) {
        if let spaceID, space(spaceID) != nil, let tab = newTab(url, title: title, in: spaceID) {
            let browser = ([lastActiveBrowser].compactMap { $0 } + openBrowsers).first { browser in
                !browser.isIncognito && browser.window?.isVisible == true
            }
            if let browser, let window = browser.window {
                browser.activate(tab)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            } else {
                openInNewWindow(tab)
            }
            return
        }
        if let browser = lastActiveBrowser, !browser.isIncognito, let window = browser.window, window.isVisible {
            browser.openTab(url, title: title)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else if usesNativeOpenWindow {
            openWindowAction?("main", url)
        } else {
            pendingMainURL = url
            openWindowAction?("main", nil)
        }
    }

    func openWindow(id: String) { openWindowAction?(id, nil) }

    /// Help › Report a Problem…: the prefilled bug report, in a normal window even when Incognito is in front.
    func reportProblem() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        openInMainWindow(ProblemReport.current(dark: dark).url)
    }

    // MARK: Window restoration

    /// macOS only reopens windows itself when "Close windows when quitting an application" is off, and it's on by
    /// default. So the app remembers its main windows and reopens them at launch.
    struct SavedWindow: Codable {
        static let key = "openWindows"
        var spaceID: String?
        var tabID: String?
        var frame: String?
        var minimized: Bool?
        var devToolsDockSide: String?
        var devToolsLastDockSide: String?

        static func load() -> [SavedWindow] {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([SavedWindow].self, from: data)) ?? []
        }
    }

    private struct WeakBrowser { weak var browser: BrowserState? }

    /// The main windows open now (not Incognito).
    var openBrowsers: [BrowserState] { browsers.compactMap(\.browser) }

    func register(_ browser: BrowserState) {
        guard !browser.isIncognito else { return }
        browsers.removeAll { $0.browser == nil || $0.browser === browser }
        browsers.append(WeakBrowser(browser: browser))
    }

    func windowWillClose(_ browser: BrowserState) {
        browsers.removeAll { $0.browser == nil || $0.browser === browser }
        if !isQuitting { saveOpenWindows() }
    }

    /// Saves the open main windows, back to front, for the next launch.
    func saveOpenWindows() {
        // Until every saved window is back, the list on disk is still the one to restore.
        guard windowsToRestore.isEmpty, pendingNativeRestorations.isEmpty else { return }
        let order = NSApp.orderedWindows
        let depth = { (browser: BrowserState) in order.firstIndex { $0 === browser.window } ?? order.count }
        let windows = browsers.compactMap(\.browser).filter {
            $0.window?.isVisible == true || $0.window?.isMiniaturized == true
        }
        // While quitting, windows already gone would leave nothing to restore; what was saved last stands.
        guard !(isQuitting && windows.isEmpty) else { return }
        let saved = windows.sorted { depth($0) > depth($1) }
            .map { SavedWindow(spaceID: $0.spaceID, tabID: $0.activeTabID, frame: $0.window?.frameDescriptor,
                               minimized: $0.window?.isMiniaturized,
                               devToolsDockSide: $0.devToolsDockSide,
                               devToolsLastDockSide: $0.devToolsLastDockSide) }
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: SavedWindow.key)
    }

    struct NativeWindowRestoration {
        let id = UUID()
        let saved: SavedWindow?
    }
    @ObservationIgnored private var pendingNativeRestorations: [UUID: NativeWindowRestoration] = [:]

    func claimNativeSavedWindow() -> NativeWindowRestoration {
        let claim = NativeWindowRestoration(saved: claimSavedWindow())
        pendingNativeRestorations[claim.id] = claim
        return claim
    }

    func finishNativeRestoration(_ claim: NativeWindowRestoration, succeeded: Bool) {
        guard pendingNativeRestorations.removeValue(forKey: claim.id) != nil else { return }
        if !succeeded, let saved = claim.saved { windowsToRestore.insert(saved, at: 0) }
    }

    /// The window a new main window brings back from the last run, if any. The first to ask opens the rest.
    func claimSavedWindow() -> SavedWindow? {
        guard !windowsToRestore.isEmpty else { return nil }
        let saved = windowsToRestore.removeFirst()
        if !openedRestoredWindows {
            openedRestoredWindows = true
            for _ in windowsToRestore { openWindowAction?("main", nil) }
        }
        return saved
    }

    func openInNewWindow(_ tab: SidebarItem) {
        if usesNativeOpenWindow {
            guard let nativeOpenTab else { showToast("Opening this tab in a new window is unavailable."); return }
            nativeOpenTab(tab.id)
            return
        }
        pendingMainTabID = tab.id
        openWindowAction?("main", nil)
    }

    // MARK: Reads

    func space(_ id: String?) -> Space? { id.flatMap { id in sidebar.spaces.first { $0.id == id } } }
    func item(_ id: String?) -> SidebarItem? { id.flatMap(sidebar.item) }

    func pinnedItems(in space: Space) -> [SidebarItem] {
        let items = sidebar.container(.pinned, in: space.id).map { sidebar.children(of: $0.id) } ?? []
        // Live folders stay off the sidebar (data and tabs intact) until the profile turns them on.
        guard Preferences.liveFoldersEnabled(for: space.profileID) else { return items.filter { $0.liveSource == nil } }
        return items
    }

    func todayTabs(in space: Space) -> [SidebarItem] { sidebar.todayTabs(in: space.id, onDevice: deviceID) }

    func favorites(profileID: String?) -> [SidebarItem] {
        guard let profileID = profileID ?? sidebar.profiles.first?.id else { return [] }
        return sidebar.favorites(profileID: profileID)
    }

    /// Tabs in sidebar order: favorites, pinned (inside expanded folders), then Today (inside expanded groups).
    func visibleTabs(in space: Space) -> [SidebarItem] {
        func flatten(_ items: [SidebarItem]) -> [SidebarItem] {
            items.flatMap { item -> [SidebarItem] in
                switch item.kind {
                case .tab: [item]
                case .folder: item.isExpanded ? flatten(sidebar.children(of: item.id)) : []
                case .container: []
                }
            }
        }
        return favorites(profileID: space.profileID) + flatten(pinnedItems(in: space))
            + flatten(sidebar.today(in: space.id, onDevice: deviceID))
    }

    /// Every tab under a space's pinned container, including collapsed folders.
    func allPinnedTabs(in space: Space) -> [SidebarItem] {
        func flatten(_ parent: String) -> [SidebarItem] {
            sidebar.children(of: parent).flatMap { $0.kind == .folder ? flatten($0.id) : [$0] }
        }
        return sidebar.container(.pinned, in: space.id).map { flatten($0.id) } ?? []
    }

    func container(of item: SidebarItem) -> SidebarItem? {
        var current: SidebarItem? = item
        while let node = current, node.kind != .container { current = self.item(node.parentID) }
        return current
    }

    func isPinned(_ tab: SidebarItem) -> Bool { container(of: tab).map { $0.containerKind != .unpinned } ?? false }
    /// In Pinned itself or a folder there; favorites don't count.
    func isInPinned(_ item: SidebarItem) -> Bool { container(of: item)?.containerKind == .pinned }
    func isFavorite(_ tab: SidebarItem) -> Bool { container(of: tab)?.containerKind == .favorites }

    /// Ad and tracker blocking for a new page, when it's on.
    func applyContentBlocking(to configuration: inout WebPage.Configuration) {
        guard Preferences.blockTrackers, let contentBlockLists else { return }
        contentBlockLists.forEach(configuration.userContentController.add)
    }

    /// A new page's first load, held until the page has its block lists if they're still compiling.
    /// `onFailure` hears why this load failed, if it does.
    func load(_ url: URL, in page: WebPage, configuration: WebPage.Configuration,
              onFailure: ((LoadFailure) -> Void)? = nil) {
        let start = { (page: WebPage) in
            let load = page.load(URLRequest(url: url))
            guard let onFailure else { return }
            Task { if let failure = await LoadFailure.of(load, page: page, url: url) { onFailure(failure) } }
        }
        guard Preferences.blockTrackers, contentBlockLists == nil else {
            start(page)
            return
        }
        awaitingBlockLists.append((configuration.userContentController, { [weak page] in
            // Unless the page went somewhere else in the meantime.
            if let page, page.url == nil { start(page) }
        }))
    }

    func dataStore(for profileID: String) -> WKWebsiteDataStore {
        guard let profile = sidebar.profiles.first(where: { $0.id == profileID }) else { return .default() }
        if let store = dataStores[profile.dataStoreID] { return store }
        let store = WKWebsiteDataStore(forIdentifier: profile.dataStoreID)
        dataStores[profile.dataStoreID] = store
        return store
    }

    func historySuggestions(_ query: String) async -> [HistoryVisit] {
        guard let store else { return [] }
        return (try? await store.historySuggestions(matching: query, limit: 6)) ?? []
    }

    // MARK: Tabs

    /// New Today tab at the top of the list, as in Arc, or right below `source` when that's a Today tab. It is this
    /// Mac's, or `device`'s, whose Today lists it.
    @discardableResult
    func newTab(_ url: URL, title: String? = nil, in spaceID: String?, below source: SidebarItem? = nil,
                onDevice device: String? = nil) -> SidebarItem? {
        guard let space = space(spaceID) ?? sidebar.spaces.first,
              let box = sidebar.container(.unpinned, in: space.id) else { return nil }
        let tab = SidebarItem(id: UUID().uuidString, spaceID: space.id, profileID: space.profileID, parentID: box.id,
                              kind: .tab, title: title ?? url.host(), url: url,
                              position: newTabPosition(in: box.id, below: source), lastActiveAt: .now,
                              deviceID: device ?? deviceID)
        commit(tab)
        return tab
    }

    /// `newTab` for several links at once, the last one on top. One change to the sidebar and the library: a change
    /// per link redraws the window for each.
    func newTabs(_ links: [(url: URL, space: Space)]) -> [SidebarItem] {
        var tops: [String: Double] = [:]
        let tabs = links.compactMap { url, space -> SidebarItem? in
            guard let box = sidebar.container(.unpinned, in: space.id) else { return nil }
            let position = tops[box.id].map { $0 - 1 } ?? newTabPosition(in: box.id, below: nil)
            tops[box.id] = position
            return SidebarItem(id: UUID().uuidString, spaceID: space.id, profileID: space.profileID, parentID: box.id,
                               kind: .tab, title: url.host(), url: url, position: position, lastActiveAt: .now,
                               deviceID: deviceID)
        }
        if !tabs.isEmpty { commit(tabs) }
        return tabs
    }

    /// The user's iPhones, iPads and other Macs, for Send to Your Devices.
    var otherDevices: [Device] { sidebar.devices.filter { $0.id != deviceID } }

    /// Send to Your Devices: the page opens on top of an iPhone's or iPad's tabs, or in another Mac's Today, in
    /// `spaceID`'s space, once sync brings it there.
    func send(_ url: URL, title: String?, in spaceID: String?, to device: Device) {
        let title = title?.isEmpty == false ? title : nil
        switch device.platform {
        case .iOS:
            guard let space = space(spaceID) ?? sidebar.spaces.first else { return }
            commit(.mobileTab(url: url, title: title, profileID: space.profileID, deviceID: device.id))
        case .macOS:
            guard newTab(url, title: title, in: spaceID, onDevice: device.id) != nil else { return }
        }
        showToast("Sent to \(device.name)")
    }

    /// Where a new tab goes in `boxID`: right below `source` when it's there, otherwise at the top.
    func newTabPosition(in boxID: String, below source: SidebarItem?) -> Double {
        let positions = sidebar.children(of: boxID).map(\.position)
        guard let source, source.parentID == boxID else { return (positions.min() ?? 1) - 1 }
        return positions.filter { $0 > source.position }.min().map { (source.position + $0) / 2 } ?? source.position + 1
    }

    func markActive(_ tab: SidebarItem) {
        guard var item = item(tab.id) else { return }
        item.lastActiveAt = .now
        item.isUnread = false
        commit(item)
    }

    /// Persists where a tab navigated (callers skip private tabs). In history it only names the visit its load
    /// recorded (`didCommitLoad`).
    func didNavigate(_ tabID: String, url: URL?, title: String) {
        guard var item = item(tabID) else { return }
        // A pinned or favorite tab keeps its saved address and title; only Today tabs follow the page.
        let pinned = isPinned(item)
        // WebKit shows about:blank for a load it refused outright; the tab keeps the address it was asked for.
        let newURL = pinned || url?.absoluteString == "about:blank" ? item.url : url ?? item.url
        // A new page without a title yet doesn't take the previous page's.
        let newTitle = pinned && item.title != nil ? item.title
            : !title.isEmpty ? title : newURL == item.url ? item.title : nil
        if item.url != newURL || item.title != newTitle {
            item.url = newURL
            item.title = newTitle
            commit(item)
        }
        // Only the page the visit was recorded for names it: the address is still the previous page's while the
        // next one loads, and that page's title may arrive before its commit is seen.
        if !title.isEmpty, let url, let visit = visitURLs[tabID], url.isSamePage(as: visit) {
            store?.updateVisitTitle(title, for: visit, profileID: item.profileID)
        }
    }

    /// A tab's page committed a new load: one history visit, at the address the load ended on (callers skip private
    /// tabs). Server redirect hops and same-document address changes (`replaceState`, fragments) never commit, so
    /// none adds a visit.
    func didCommitLoad(_ tabID: String, url: URL?) {
        guard let item = item(tabID), let url, url.scheme?.hasPrefix("http") == true else {
            visitURLs[tabID] = nil
            return
        }
        visitURLs[tabID] = url
        // The title at commit may still be the previous page's; the page's own arrives through `didNavigate`.
        store?.recordVisit(profileID: item.profileID, url: url, title: nil)
    }

    /// A settled page changed address on its own (`pushState`, as single-page sites navigate): a new page in history,
    /// unless only the fragment changed (callers skip private tabs and pages still loading). `replaceState` while a
    /// load is in flight (a search page tidying its address) adds none.
    func didChangeAddress(_ tabID: String, url: URL?, title: String) {
        guard let item = item(tabID), let url, url.scheme?.hasPrefix("http") == true,
              visitURLs[tabID].map({ !url.isSamePage(as: $0) }) ?? true else { return }
        visitURLs[tabID] = url
        store?.recordVisit(profileID: item.profileID, url: url, title: title.isEmpty ? nil : title)
    }

    /// Closing a Today tab archives it; ⌘⇧T brings it back, with the others of its `batch` (tabs closed together, whose
    /// pages go one by one).
    func archive(_ tab: SidebarItem, reason: String = "closed", toast: Bool = true, batch: UUID? = nil) {
        guard let entry = archiveEntry(tab, reason: reason) else { return }
        var count = 1
        // Another tab may have closed in between.
        if let batch, let index = closedTabs.lastIndex(where: { $0.batch == batch }) {
            closedTabs[index].tabs.append(entry)
            count = closedTabs[index].tabs.count
        } else {
            closedTabs.append((batch, [entry]))
        }
        if toast { showToast(count > 1 ? "Archived \(count) tabs" : "Tab archived", canUndo: true) }
    }

    private func archiveEntry(_ tab: SidebarItem, reason: String) -> (tab: SidebarItem, archiveID: String?)? {
        // A second close of the same tab (a double click, say) would archive it twice.
        guard item(tab.id) != nil else { return nil }
        let outcome: ArchiveOutcome?
        do { outcome = try store?.archive(tab, reason: reason) } catch {
            showError("Couldn't archive this tab. Try again.", error)
            return nil
        }
        show([tombstone(tab)])
        // Undo after the sweep got there first would bring back a tab that is also in the archive.
        guard case .archived(let entry)? = outcome else { return nil }
        return (tab, entry?.id)
    }

    /// Archives every Today tab as one batch, so Undo brings them all back.
    func clearToday(in space: Space) {
        // Tabs in this Mac's groups go too, and the emptied groups with them; Undo restores both. Another Mac's groups,
        // hidden here, stay.
        let (tabs, groups) = sidebar.clearable(in: space.id, onDevice: deviceID)
        guard !tabs.isEmpty else { return }
        archiveBatch(tabs, removing: groups, reason: "cleared",
                     toast: String(inflecting: "Archived ^[\(tabs.count) tab](inflect: true)"))
    }

    /// Archive Group: every tab in a Today group goes to the Archive and the group with them, as one batch that Undo
    /// and ⌘⇧T bring back whole. No confirmation, as for any Today tab.
    func archiveGroup(_ group: SidebarItem) {
        guard item(group.id) != nil else { return }
        let inside = sidebar.descendants(of: group.id)
        let tabs = inside.filter { $0.kind == .tab }
        let folders = [group] + inside.filter { $0.kind == .folder }
        for browser in openBrowsers { tabs.map(\.id).forEach(browser.unload) }
        let name = group.title ?? Sidebar.newGroupTitle
        archiveBatch(tabs, removing: folders, reason: "closed",
                     toast: String(inflecting: "Archived \u{201C}\(name)\u{201D} (^[\(tabs.count) tab](inflect: true))"))
    }

    /// Archives `tabs` and removes `folders` in one write, as one undoable close.
    private func archiveBatch(_ tabs: [SidebarItem], removing folders: [SidebarItem], reason: String, toast: String) {
        guard let store else { return }
        let now = Date.now
        let emptied = folders.map { tombstone($0, at: now) }
        let archived: [ArchiveOutcome]
        do {
            archived = try store.archive(tabs, reason: reason, saving: emptied, at: now)
        } catch {
            showError("Couldn't archive these tabs. Try again.", error)
            return
        }
        show(tabs.map { tombstone($0, at: now) } + emptied)
        // Tabs the sweep archived first stay archived on Undo.
        let entries = zip(tabs, archived).compactMap { tab, outcome -> (tab: SidebarItem, archiveID: String?)? in
            guard case .archived(let entry) = outcome else { return nil }
            return (tab, entry?.id)
        }
        // Tabs first: the window shows the first restored item, a tab when the batch has one.
        closedTabs.append((nil, entries + folders.map { (tab: $0, archiveID: nil) }))
        showToast(toast, canUndo: true)
    }

    /// Restores the last close (all of a Clear's tabs) and returns the first restored tab.
    func reopenClosedTab() -> SidebarItem? {
        var batch: [(tab: SidebarItem, archiveID: String?)] = []
        // A tab whose space, profile or folder was deleted since stays in the Archive: there's nowhere to put it back.
        while batch.isEmpty, let last = closedTabs.popLast()?.tabs {
            // A Clear's tabs can sit in its folders, which come back with them.
            let kept = Set(last.filter { item($0.tab.parentID) != nil }.map(\.tab.id))
            batch = last.filter { item($0.tab.parentID) != nil || $0.tab.parentID.map(kept.contains) == true }
        }
        guard !batch.isEmpty else { return nil }
        let restored = batch.map { tab, _ in
            var restored = tab
            restored.deletedAt = nil
            restored.lastActiveAt = .now
            return restored
        }
        commit(restored)
        for case let (_, archiveID?) in batch { try? store?.removeFromArchive(archiveID) }
        return restored.first
    }

    func restore(_ item: ArchiveItem) -> SidebarItem? {
        // A favorite has no space: it comes back in a space of its own profile that has Today, this window's first.
        let current = space(lastActiveBrowser?.spaceID)
        let candidates = (current.map { [$0] } ?? []) + sidebar.spaces
        let profileSpace = candidates.first { $0.profileID == item.profileID && sidebar.container(.unpinned, in: $0.id) != nil }
        // The entry stays in the Archive unless the tab really came back, and never in another profile's space.
        guard let spaceID = item.spaceID ?? profileSpace?.id,
              let tab = newTab(item.url, title: item.title, in: spaceID) else {
            showToast("Couldn't restore this tab: its profile has no space to open it in.")
            return nil
        }
        try? store?.removeFromArchive(item.id)
        return tab
    }

    /// Pinned → Today; Today or Favorites → Pinned.
    func togglePin(_ tab: SidebarItem) {
        let unpinning = isPinned(tab) && !isFavorite(tab)
        guard let spaceID = tab.spaceID ?? lastActiveBrowser?.spaceID,
              let target = sidebar.container(unpinning ? .unpinned : .pinned, in: spaceID) else { return }
        move(tab.id, into: target.id, before: nil)
        showToast(unpinning ? "Unpinned" : "Pinned")
    }

    /// Moves a tab or folder to another space, keeping it pinned or in Today. Returns it as it is there.
    @discardableResult
    func move(_ tab: SidebarItem, to space: Space) -> SidebarItem? {
        guard let target = sidebar.container(isPinned(tab) ? .pinned : .unpinned, in: space.id) else { return nil }
        return item(move(tab.id, into: target.id, before: nil))
    }

    func addToFavorites(_ tab: SidebarItem) {
        guard let box = sidebar.favoritesContainer(profileID: tab.profileID) else { return }
        move(tab.id, into: box.id, before: nil)
    }

    func toggleExpanded(_ folder: SidebarItem) {
        var item = folder
        item.isExpanded.toggle()
        commit(item)
    }

    func rename(_ item: SidebarItem, to title: String) {
        var item = item
        item.title = title
        commit(item)
    }

    func newFolder(in space: Space) {
        guard let box = sidebar.container(.pinned, in: space.id) else { return }
        let folder = SidebarItem(id: UUID().uuidString, spaceID: space.id, profileID: space.profileID,
                                 parentID: box.id, kind: .folder, title: "New Folder",
                                 position: sidebar.nextPosition(in: box.id))
        commit(folder)
    }

    /// A Pull Requests live folder at the end of the space's Pinned, listing Created by Me and Review Requests.
    @discardableResult
    func newLiveFolder(in space: Space) -> SidebarItem? {
        guard let box = sidebar.container(.pinned, in: space.id) else { return nil }
        let folder = SidebarItem(id: UUID().uuidString, spaceID: space.id, profileID: space.profileID,
                                 parentID: box.id, kind: .folder, title: "Pull Requests",
                                 position: sidebar.nextPosition(in: box.id),
                                 liveSource: LiveSource(provider: LiveSource.githubPulls,
                                                        filters: GitHubPullFilter.defaults.map(\.rawValue)))
        commit(folder)
        LiveFolderRefresher.shared.refreshNow()
        return folder
    }

    /// Changes what a live folder lists, and refreshes it.
    func updateLiveSource(_ folder: SidebarItem, _ change: (inout LiveSource) -> Void) {
        guard var item = item(folder.id), var source = item.liveSource else { return }
        change(&source)
        guard source != item.liveSource else { return }
        item.liveSource = source
        commit(item)
        LiveFolderRefresher.shared.refreshNow()
    }

    /// A folder's emoji or SF Symbol; nil goes back to the folder glyph.
    func setIcon(_ folder: SidebarItem, to icon: String?) {
        guard var item = item(folder.id), item.icon != icon else { return }
        item.icon = icon
        commit(item)
    }

    /// Every address in a folder, one per line, on the clipboard.
    func copyAllLinks(in folder: SidebarItem) {
        let links = descendants(of: folder.id).compactMap { $0.kind == .tab ? $0.url?.absoluteString : nil }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        showToast(String(inflecting: "Copied ^[\(links.count) link](inflect: true)"))
    }

    /// Deletes a folder with everything in it. A live folder's own tabs simply go (the source lists them again); the
    /// rest move to the Archive.
    func deleteFolder(_ folder: SidebarItem) {
        guard item(folder.id) != nil, let store else { return }
        let inside = descendants(of: folder.id)
        let tabs = inside.filter { $0.kind == .tab }
        for browser in openBrowsers { tabs.map(\.id).forEach(browser.unload) }
        let now = Date.now
        let folders = ([folder] + inside.filter { $0.kind == .folder }).map { tombstone($0, at: now) }
        let isLive = { (tab: SidebarItem) in folder.liveSource != nil && tab.isLiveChild(of: folder) }
        let live = tabs.filter(isLive)
        let archived = tabs.filter { !isLive($0) }
        do {
            try store.archive(archived, reason: "closed", saving: folders + live.map { tombstone($0, at: now) }, at: now)
        } catch {
            showError("Couldn't delete this folder. Try again.", error)
            return
        }
        show(folders + tabs.map { tombstone($0, at: now) })
    }

    /// A new folder around `tab`, in the tab's own container (Today or Pinned); the tab moves inside.
    @discardableResult
    func addToNewFolder(_ tab: SidebarItem) -> SidebarItem? {
        guard let parent = container(of: tab) else { return nil }
        let folder = SidebarItem(id: UUID().uuidString, spaceID: tab.spaceID, profileID: tab.profileID,
                                 parentID: parent.id, kind: .folder, title: "New Folder",
                                 position: sidebar.nextPosition(in: parent.id))
        commit(folder)
        move(tab.id, into: folder.id, before: nil)
        return folder
    }

    /// Moves an item under `parentID`, before `beforeID` (or last). Keeps folders out of favorites and out of
    /// their own subtree, and carries the space across for whole folders. Returns the item's id there, new when it
    /// changed profile (`reopen`); nil when it can't go.
    @discardableResult
    func move(_ id: String, into parentID: String, before beforeID: String?) -> String? {
        guard id != parentID, id != beforeID, var item = self.item(id), item.kind != .container,
              let parent = self.item(parentID) else { return nil }
        var parentID = parentID, beforeID = beforeID
        let targetContainer = container(of: parent)
        if item.kind == .folder, targetContainer?.containerKind == .favorites || isDescendant(parentID, of: id) { return nil }
        // Groups don't nest: a folder dropped on a group, or on a row in one, lands before that group.
        if item.kind == .folder, targetContainer?.containerKind == .unpinned, parent.kind == .folder,
           let group = topLevelGroup(containing: parent), let today = group.parentID {
            guard group.id != id else { return nil }
            parentID = today
            beforeID = group.id
        }
        let siblings = sidebar.children(of: parentID).filter { $0.id != id }
        if let beforeID, let index = siblings.firstIndex(where: { $0.id == beforeID }) {
            let next = siblings[index].position
            item.position = index > 0 ? (siblings[index - 1].position + next) / 2 : next - 1
        } else {
            item.position = (siblings.last?.position ?? -1) + 1
        }
        // A tab or group moved into Today becomes this Mac's, with everything in it; pinned and favorite items are
        // every device's.
        let entersToday = targetContainer?.containerKind == .unpinned && container(of: item)?.containerKind != .unpinned
        let leavesToday = targetContainer?.containerKind != .unpinned && container(of: item)?.containerKind == .unpinned
        let device: String?? = entersToday ? .some(deviceID) : targetContainer?.containerKind != .unpinned ? .some(nil) : .none
        if let device { item.deviceID = device }
        item.parentID = parentID
        let spaceID = targetContainer?.containerKind == .favorites ? nil : parent.spaceID
        var changed = [item]
        // Moved or dragged to another space by hand: site rules leave this tab alone from now on.
        if item.spaceID != nil, spaceID != nil, item.spaceID != spaceID { setSpaceOverride(item) }
        if item.kind == .folder, item.spaceID != spaceID || entersToday || leavesToday {
            // A group is one level deep: a folder coming into Today takes its subfolders' tabs in and drops them.
            let flattened = entersToday ? sidebar.flattened(item) : []
            let inside = flattened.isEmpty ? descendants(of: id) : flattened
            changed += inside.map { var d = $0; d.spaceID = spaceID; if let device { d.deviceID = device }; return d }
        }
        changed[0].spaceID = spaceID
        if item.profileID != parent.profileID { return reopen(changed, inProfile: parent.profileID) }
        commit(changed)
        return id
    }

    /// A tab or folder that moved to another profile, as `moved` places it: a page can't change sessions, so its tabs
    /// open again there as new ones and the old ones go. Windows showing one of them follow. A live folder's own tabs
    /// get the ids its next refresh gives them, so it doesn't list them twice. Returns the first item's new id.
    private func reopen(_ moved: [SidebarItem], inProfile profileID: String) -> String? {
        let live = moved.filter { $0.liveSource != nil }
        let staying = moved.filter { $0.deletedAt == nil }
        var ids = Dictionary(uniqueKeysWithValues: staying.map { ($0.id, UUID().uuidString) })
        for tab in staying {
            guard let folder = live.first(where: tab.isLiveChild), let folderID = ids[folder.id], let url = tab.url else { continue }
            ids[tab.id] = SidebarItem.liveChildID(folderID: folderID, url: url)
        }
        let copies = staying.map { old in
            var copy = old
            copy.id = ids[old.id]!
            copy.profileID = profileID
            if let parent = old.parentID.flatMap({ ids[$0] }) { copy.parentID = parent }
            return copy
        }
        let following = openBrowsers.compactMap { browser in
            browser.activeTabID.flatMap { ids[$0] }.map { (browser, $0) }
        }
        for browser in openBrowsers {
            if let split = browser.split, moved.contains(where: { split.contains($0.id) }) { browser.split = nil }
            moved.filter { $0.kind == .tab }.map(\.id).forEach(browser.unload)
        }
        for old in moved.compactMap({ item($0.id) }) where old.kind == .tab {
            // Moved again before its first page closed: that page's replacement is now this copy.
            for (id, moved) in reopened where moved.copyID == old.id { reopened[id]?.copyID = ids[old.id] }
            keepUntilClosed(old, copyID: ids[old.id])
        }
        commit(copies + moved.compactMap { item($0.id) }.map { tombstone($0) })
        copies.forEach(setSpaceOverride)
        live.forEach { LiveFolderRefresher.shared.moved($0.id, ids: ids) }
        for (browser, id) in following { if let tab = item(id) { browser.activate(tab) } }
        if !live.isEmpty { LiveFolderRefresher.shared.refreshNow() }
        return ids[moved[0].id]
    }

    /// Tabs `reopen` removed whose page is still closing, by id: where each was, and its replacement if it has one.
    @ObservationIgnored private var reopened: [String: (tab: SidebarItem, containerID: String, copyID: String?)] = [:]

    private func keepUntilClosed(_ tab: SidebarItem, copyID: String?) {
        guard let container = container(of: tab), openBrowsers.contains(where: { $0.hasOpenPage(tab.id) }) else { return }
        reopened[tab.id] = (tab, container.id, copyID)
    }

    func reopenedTabClosed(_ tabID: String) { reopened[tabID] = nil }

    /// The user kept a page open ("Leave site?", Cancel) whose tab moved to another profile: the tab goes back to
    /// where it was, and its replacement goes. Returns the tab.
    func undoReopen(_ tabID: String) -> SidebarItem? {
        guard item(tabID) == nil, let moved = reopened.removeValue(forKey: tabID),
              item(moved.containerID) != nil else { return nil }
        var tab = moved.tab
        // Its folder moved without it.
        if item(tab.parentID) == nil { tab.parentID = moved.containerID }
        let copy = moved.copyID.flatMap(item)
        if let copy {
            // Its page can be kept open the same way; then it stays too.
            keepUntilClosed(copy, copyID: nil)
            openBrowsers.forEach { $0.unload(copy.id) }
        }
        commit([tab] + [copy].compactMap { $0 }.map { tombstone($0) })
        return item(tabID)
    }

    /// The group in Today that holds `item` (or is it).
    private func topLevelGroup(containing item: SidebarItem) -> SidebarItem? {
        var current = item
        while let parent = self.item(current.parentID), parent.kind != .container { current = parent }
        return current.kind == .folder ? current : nil
    }

    private func descendants(of id: String) -> [SidebarItem] { sidebar.descendants(of: id) }

    private func isDescendant(_ id: String, of ancestor: String) -> Bool {
        var current = item(id)
        while let node = current {
            if node.id == ancestor { return true }
            current = item(node.parentID)
        }
        return false
    }

    // MARK: Spaces

    func isLastSpaceOfProfile(_ space: Space) -> Bool {
        !sidebar.spaces.contains { $0.id != space.id && $0.profileID == space.profileID }
    }

    /// What deleting a space takes with it, for its confirmation.
    func deletionMessage(for space: Space) -> String {
        let tabs = "Its tabs move to the Archive, on all your devices."
            + (routes(in: space).isEmpty ? "" : " Sites that open here stop being routed.")
        guard isLastSpaceOfProfile(space), let profile = sidebar.profiles.first(where: { $0.id == space.profileID })
        else { return tabs }
        return tabs + " It's the last space of the \(profile.name) profile, so the profile is removed too: its "
            + "favorites move to the Archive, and its site data, like logins and cookies, is deleted."
    }

    /// Deletes a space; windows showing it move to another first. The library keeps at least one space.
    func deleteSpace(_ space: Space) {
        guard let other = sidebar.spaces.first(where: { $0.id != space.id }) else { return }
        let windows = browsers.compactMap(\.browser)
        // Its pages close before any window leaves it, so a video playing there doesn't float as the window moves on.
        let tabIDs = sidebar.items.filter { $0.spaceID == space.id && $0.kind == .tab }.map(\.id)
        for browser in windows { tabIDs.forEach(browser.unload) }
        for browser in windows where browser.spaceID == space.id { browser.switchSpace(to: other.id) }
        do {
            try store?.deleteSpace(space.id)
            PageMemoryCapture.shared.forget(spaceID: space.id)
        } catch { showError("Couldn't delete this space. Try again.", error) }
    }

    /// WebKit won't delete a data store while a page uses it, so a deleted profile's pages close first: its tabs and
    /// peeks in every window, its extensions, and Quick Windows (which close themselves, `QuickWindow`).
    private func closePages(of profileIDs: Set<String>, tabIDs: [String]) {
        for browser in browsers.compactMap(\.browser) {
            tabIDs.forEach(browser.unload)
            // Tabs another Mac archived in an earlier sync batch already left the sidebar; their pages still hold
            // the profile's data store.
            browser.unloadPagesWithoutTabs()
            if let peek = browser.peek, peek.profileID.map(profileIDs.contains) ?? false { browser.peek = nil }
        }
        #if !BOAZ_CHROMIUM
        Extensions.shared.forget(profileIDs: profileIDs)
        #endif
    }

    /// A deleted profile's WebKit data on this Mac (logins, cookies, caches), deleted here or on another device.
    /// Recorded first, so what doesn't go now (a download still using it, a quit) goes at next launch.
    private func removeSiteData(_ identifiers: [UUID]) {
        guard !identifiers.isEmpty else { return }
        identifiers.forEach { dataStores[$0] = nil }
        func setPending(_ change: (inout Set<String>) -> Void) {
            var pending = Set(UserDefaults.standard.stringArray(forKey: Self.pendingSiteDataKey) ?? [])
            change(&pending)
            UserDefaults.standard.set(pending.sorted(), forKey: Self.pendingSiteDataKey)
        }
        setPending { $0.formUnion(identifiers.map(\.uuidString)) }
        Task {
            for id in identifiers {
                // Closed pages let go of the store once their views are gone.
                for attempt in 1...5 {
                    do {
                        try await WKWebsiteDataStore.remove(forIdentifier: id)
                        setPending { $0.remove(id.uuidString) }
                        break
                    } catch {
                        guard attempt == 5 else { try? await Task.sleep(for: .seconds(attempt)); continue }
                        Self.log.error("Removing site data \(id) failed; next launch retries: \(String(describing: error))")
                    }
                }
            }
        }
    }

    func update(_ space: Space, save: Bool = true) {
        var space = space
        space.modifiedAt = .now
        if let index = sidebar.spaces.firstIndex(where: { $0.id == space.id }) { sidebar.spaces[index] = space }
        guard save else { return }
        do { try store?.save([space]) } catch { showError("Couldn't save your changes. Try again.", error) }
    }

    // MARK: Helpers

    func commit(_ item: SidebarItem) { commit([item]) }

    func commit(_ items: [SidebarItem]) {
        let items = items.map { var item = $0; item.modifiedAt = .now; return item }
        let wasPinned = Set(items.filter { item($0.id).map(isInPinned) == true }.map(\.id))
        show(items)
        BurstStages.begin("PinnedCheck")
        PinnedTabNamer.shared.committed(items, wasPinned: wasPinned)
        BurstStages.end()
        BurstStages.begin("SaveQueued")
        defer { BurstStages.end() }
        // Every tab click and navigation lands here, so the write never holds up the main thread.
        store?.saveInBackground(items) { [weak self] error in
            guard let self else { return }
            unsaved.drop(items)
            // Back to what the library has: no copy of it comes for a change that wasn't saved.
            let snapshots = snapshots
            recovery?.cancel()
            recovery = Task {
                guard let saved = try? await self.store?.loadSidebar(), !Task.isCancelled,
                      snapshots == self.snapshots else { return }
                self.sidebar = self.unsaved.applied(to: saved)
            }
            showError("Couldn't save your changes. Try again.", error)
        }
        if BurstStages.isOn, let store {
            let queued = BurstStages.now
            Task.detached {
                await store.waitForQueuedWrites()
                let written = BurstStages.now
                await BurstStages.record("SaveWritten", from: queued, to: written)
            }
        }
    }

    /// Shows changes at once, and keeps them until the library's copies have them.
    private func show(_ items: [SidebarItem]) {
        BurstStages.begin("ModelChanged")
        defer { BurstStages.end() }
        unsaved.add(items)
        sidebar.upsert(items)
    }

    private func tombstone(_ item: SidebarItem, at date: Date = .now) -> SidebarItem {
        var item = item
        item.deletedAt = date
        item.modifiedAt = date
        return item
    }

    /// A failure in plain words; the system's own description goes to the log, where it helps, not the toast.
    func showError(_ message: String, _ error: any Error) {
        Self.log.error("\(message, privacy: .public) \(String(describing: error))")
        showToast(message)
    }

    func showToast(_ message: String, canUndo: Bool = false, action: Toast.Action? = nil, scope: Toast.Scope? = nil) {
        let toast = Toast(message: message, canUndo: canUndo, action: action, scope: scope)
        let canUndo = canUndo || action != nil
        withMotion(.standard) { self.toast = toast }
        // Toasts are visual only; VoiceOver hears them, and gets longer to reach Undo.
        AccessibilityNotification.Announcement(message).post()
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        Task {
            try? await Task.sleep(for: .seconds(UITestMode.toastSeconds ?? (canUndo ? (voiceOver ? 10 : 5) : 2.5)))
            if self.toast == toast { withMotion(.standard) { self.toast = nil } }
        }
    }
}
