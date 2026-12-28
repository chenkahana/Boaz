import AppKit
import BoazKit
import Carbon
import SwiftUI
import WebKit

/// One browser window: which space and tab it shows, its live web pages, split view, peek and command bar.
@Observable
final class BrowserState {
    var devToolsDockSide: String = "right"
    var devToolsLastDockSide: String = "right"
    @ObservationIgnored var restoreChromiumDockPreferences: ((String, String) -> Void)?

    var manageChromiumExtensions: (() -> Void)?
    var reviewPreviousChromiumExtensions: (() -> Void)?
    enum CommandMode: Equatable { case newTab, currentTab, split }

    struct Split: Equatable {
        var leading: String
        var trailing: String
        var fraction: CGFloat = 0.5
        func contains(_ id: String?) -> Bool { id == leading || id == trailing }
    }

    struct Peek: Identifiable {
        let id = UUID()
        let page: WebPage?
        let profileID: String?
        #if BOAZ_CHROMIUM
        var nativePage: EnginePage? = nil
        var backdrop: NSImage? = nil
        #endif
    }

    struct SpaceEditorRequest: Identifiable {
        let id = UUID()
        var spaceID: String?
    }
    struct RenameRequest: Identifiable {
        enum Target { case item(SidebarItem), space(Space) }
        let id = UUID()
        let target: Target
        var text: String
    }

    let isIncognito: Bool
    /// The tabs picked with ⌘ and ⇧ in the sidebar (`BrowserState+TabSelection`). Opening another tab ends it.
    var tabSelection = TabSelection()
    /// The picked tab a plain press is on: it opens on release, unless the press picks them all up.
    @ObservationIgnored var pressedSelectedTabID: String?
    /// The close each tab was part of (`closeTogether`), until its page is gone.
    @ObservationIgnored private var closeBatches: [String: UUID] = [:]
    var currentSpaceID: String? {
        didSet {
            if oldValue != currentSpaceID { tabSelection = TabSelection() }
            #if BOAZ_CHROMIUM
            if oldValue != currentSpaceID { chromiumSpaceChanged?() }
            #endif
        }
    }
    /// Direction the space column slides in from on the next switch.
    var spaceEdge: Edge = .trailing
    var activeTabID: String? {
        didSet {
            if oldValue != activeTabID {
                tabSelection = TabSelection()
                let previous = Self.pagesInView(oldValue, split)
                pagesInViewChanged(from: previous)
                #if BOAZ_CHROMIUM
                if !applyingChromiumActivation, let activeTabID, let engine = enginePages[activeTabID], engine.kind == .chromium {
                    activateChromiumPage?(engine)
                }
                chromiumLayoutChanged?()
                if ChromiumIdleFreeze.needsPass(previous: previous, current: pagesInView) {
                    scheduleChromiumIdleFreeze()
                }
                #endif
            }
        }
    }
    var split: Split? {
        didSet {
            if oldValue != split {
                let previous = Self.pagesInView(activeTabID, oldValue)
                pagesInViewChanged(from: previous)
                #if BOAZ_CHROMIUM
                chromiumLayoutChanged?()
                if ChromiumIdleFreeze.needsPass(previous: previous, current: pagesInView) {
                    scheduleChromiumIdleFreeze()
                }
                #endif
            }
        }
    }
    var peek: Peek?
    /// Each tab's site colors (`SiteEdges`), read from its page; the sidebar's open tab wears its `left` color.
    /// Observed per tab, so a background tab's colors arriving don't redraw the open one.
    @ObservationIgnored let siteEdges = ObservedDictionary<String, SiteEdges>()
    /// The document and title each tab's colors were last read for (`followSiteEdges`); the title is nil until a
    /// reading lands, so a read that failed is tried again on the page's next event.
    @ObservationIgnored private var siteEdgeDocuments: [String: (document: String, title: String?)] = [:]
    @ObservationIgnored private var siteEdgeTasks: [String: Task<Void, Never>] = [:]
    /// A new document's page with no colors remembered keeps the colors before for a moment (`followSiteEdges`).
    @ObservationIgnored private var siteEdgeHolds: [String: Task<Void, Never>] = [:]
    /// Each WebKit tab's finished loads, so a reload of the same address counts as a new document.
    @ObservationIgnored private var webKitLoads: [String: Int] = [:]
    /// A window a page opened as a pop-up, such as a sign-in (`PagePopups`).
    var popup: PagePopup?
    var commandMode: CommandMode? {
        didSet {
            if commandMode == nil {
                endTypeAhead()
                newTabAnchor = nil
                searchSuggestions.clear()
            } else if oldValue == nil {
                PerformanceSignposts.untilDrawn("CommandBar")
                beginTypeAhead()
            }
        }
    }
    /// The command bar's search engine suggestions. Kept across bars so the warm connection and cached answers
    /// outlive one bar.
    let searchSuggestions = SearchSuggestions()
    /// The tab a `.newTab` command bar opened from (the Tab menu's "New Tab Below"); the next tab it commits goes
    /// right below it. Cleared whenever the bar closes.
    @ObservationIgnored var newTabAnchor: SidebarItem?
    /// Changes each time the command bar opens, so a bar reopened during its closing animation starts empty.
    private(set) var commandSession = UUID()
    /// The zoom level the tag at the top right shows, while it shows (`zoom(_:)`).
    private(set) var zoomTag: Double?
    @ObservationIgnored private var zoomTagTimer: Task<Void, Never>?
    var sidebarVisible = true { didSet { updateTrafficLights() } }
    var sidebarPeeking = false { didSet { updateTrafficLights() } }
    var findVisible = false
    /// The space editor sheet: a new space (nil id) or the space with this id.
    var spaceEditor: SpaceEditorRequest?
    /// The theme as Customize Space is editing it, shown on that space until it's saved or cancelled.
    var themePreview: Data?
    var rename: RenameRequest?
    /// The space whose deletion is waiting for confirmation.
    var spaceToDelete: Space?
    /// The unloaded pinned tab a middle-click asked to remove, waiting for confirmation.
    var pinnedTabToRemove: SidebarItem?
    /// The folder whose deletion is waiting for confirmation.
    var folderToDelete: SidebarItem?
    #if !BOAZ_CHROMIUM
    var extensionSheet: ExtensionSheet?
    #endif
    /// Summarize/Ask or a tidy preview (`MacAISheet`).
    var ai: AIRequest?
    /// Each space's Ask conversation in this window, in memory only; dropped with the window or when AI is off.
    @ObservationIgnored private var askConversations: [String: AskConversation] = [:]
    /// The Ask Boaz chat panel beside the page (View › Ask Boaz); it shows the current space's conversation.
    var askPanelVisible = false
    var showImport = false
    var onboarding: OnboardingView.Step?
    /// The Library popover (Media, Downloads, Spaces, Archive), opened from the sidebar's bottom-left
    /// button or the Downloads… menu item; always opens on the Downloads pane.
    var libraryPanelPresented = false
    /// Downloads flying from the click that started them to the Library button (`DownloadFlightLayer`).
    var downloadFlights: [DownloadFlight] = []
    /// Bumped as each flight lands, so the Library button bounces to take it.
    var downloadArrivals = 0
    /// Which way the basket tips as the last one lands: 1 when it came from the right, -1 from the left.
    var catchTilt = 1.0
    /// The downloads running now, shown as a ring around the Library button (`DownloadRing`).
    var downloadProgress: DownloadProgress?
    /// The Library button's frame in `DownloadFlight.space` while a sidebar shows it.
    @ObservationIgnored var libraryButtonFrame: CGRect?
    /// The last mouse-down in this window, in `DownloadFlight.space`: where a download it starts flies from.
    @ObservationIgnored var lastClick: (point: CGPoint, time: ContinuousClock.Instant)?
    private(set) var incognitoTabs: [SidebarItem] = []
    /// The load each tab's page shows as failed. Kept here so ⌘R retries a refused address as Try Again does.
    var loadFailures: [String: LoadFailure] = [:]
    /// The Develop menu's per-tab settings.
    let devTools = DevTools()

    // Touched while views render (page(for:)) or only by actions: not observed.
    @ObservationIgnored let model = MacModel.shared
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var pages: [String: WebPage] = [:]
    private var enginePages: [String: EnginePage] = [:]
    private var chromiumPinnedLandings: [String: (pageID: UUID, url: URL)] = [:]
    var activeEnginePage: EnginePage? { activeTabID.flatMap { enginePages[$0] } }
    private let privateEngineProfileID = UUID().uuidString
    #if BOAZ_CHROMIUM
    struct ChromiumPreview {
        let url: URL
        let navigation: UInt64
        let image: NSImage
        let capturedAt: Date
    }
    private var chromiumPreviews: [String: ChromiumPreview] = [:]
    func chromiumPreview(for tabID: String, url: URL?) -> NSImage? {
        guard let preview = chromiumPreviews[tabID], preview.url == url else { return nil }
        return preview.image
    }
    func cacheChromiumPreview(_ data: Data, tabID: String, adapter: ChromiumEnginePageAdapter,
                              url: URL, navigation: UInt64) -> Bool {
        BurstStages.begin("PreviewKept")
        defer { BurstStages.end() }
        guard cachedChromiumPage(for: tabID) === adapter, adapter.state.lifecycle == .active,
              adapter.state.navigationID == navigation, adapter.state.url == url,
              !adapter.state.isLoading, adapter.state.loadFailure == nil,
              window?.isVisible == true, let image = NSImage(data: data) else { return false }
        chromiumPreviews[tabID] = ChromiumPreview(url: url, navigation: navigation,
                                                image: image, capturedAt: Date())
        if let tab = tab(tabID), !isPrivate(tab) { TabSnapshots.save(data, tabID: tabID, url: url, profileID: tab.profileID) }
        // Full-size looks are large: keep at most 20, and at most about 100 MP drawn (~400 MB), oldest out first.
        func pixels(_ image: NSImage) -> Int { image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0 }
        while chromiumPreviews.count > 20 || chromiumPreviews.values.reduce(0, { $0 + pixels($1.image) }) > 100_000_000,
              chromiumPreviews.count > 1,
              let oldest = chromiumPreviews.filter({ $0.key != tabID })
                .min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key {
            chromiumPreviews[oldest] = nil
        }
        return true
    }
    /// After an unload or a relaunch, the tab's last look comes back from disk while its page loads.
    func restoreChromiumPreview(tabID: String, url: URL?) async {
        guard chromiumPreviews[tabID] == nil, let url, let tab = tab(tabID), !isPrivate(tab),
              let data = await TabSnapshots.load(tabID: tabID, url: url, profileID: tab.profileID),
              chromiumPreviews[tabID] == nil, let image = NSImage(data: data) else { return }
        chromiumPreviews[tabID] = ChromiumPreview(url: url, navigation: 0, image: image, capturedAt: .distantPast)
    }
    @ObservationIgnored var createChromiumPeekPage: ((URL) throws -> EnginePage)?
    /// A page for a tab's saved page (`showChromiumSnapshot`), in the tab's profile, with scripts off.
    @ObservationIgnored var createChromiumSnapshotPage: ((SidebarItem, URL) throws -> EnginePage)?
    @ObservationIgnored private var chromiumPeekTask: Task<Void, Never>?
    @ObservationIgnored private var queuedChromiumPeek: (url: URL, profileID: String?)?
    private(set) var chromiumPeekClosing = false
    var hasWebKitPages: Bool { !pages.isEmpty }
    @ObservationIgnored var updateChromiumExternalTabCount: ((UInt32) -> Bool)?
    private var engineRoutingFailures: Set<String> = []
    private var engineChoices: [String: BrowserEngineKind] = [:]
    @ObservationIgnored private var engineRulesRevision: UInt64 = 0
    @ObservationIgnored private var cachedEngineRules: [String: [SiteEngineRule]] = [:]
    @ObservationIgnored private var pendingEngineSwitches: [String: URL?] = [:]
    @ObservationIgnored private var reservedWebKitTabs: Set<String> = []

    private struct ProtectedTransition {
        let rule: SiteEngineRule
        let url: URL
    }
    @ObservationIgnored private var protectedTransitions: [String: ProtectedTransition] = [:]

    func protectedMediaRequested(page handle: BoazHostPage, navigation: UInt64,
                                 profile: EngineProfileIdentity, keySystem: ProtectedMediaService.KeySystem) {
        guard keySystem == .widevine || keySystem == .playReady,
              keySystem != .widevine || !ProtectedMediaService.widevineAvailable,
              let entry = enginePages.first(where: { ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == handle }),
              let page = entry.value.adapter as? ChromiumEnginePageAdapter,
              page.profile == profile, page.state.navigationID == navigation,
              page.state.lifecycle == .active,
              !pendingChromiumUnloads.contains(entry.key), pendingEngineSwitches[entry.key] == nil,
              let item = tab(entry.key), let url = page.state.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host() else { return }
        // A DRM key-system request is also a capability probe (news sites do it on load). Only a known streaming
        // service moves to WebKit by itself; anything else stays in Chromium with its extensions.
        guard SiteEngineRule.isKnownProtectedService(url) else { return }
        do {
            if !isIncognito {
                guard let store = model.store else { throw EnginePageError.unavailable }
                guard try store.tabEngine(tabID: item.id, profileID: item.profileID) != .chromium else { return }
                let rules = try store.siteEngineRules(profileID: item.profileID)
                guard !rules.contains(where: { $0.reason == .user && $0.matches(url) }) else { return }
            }
            let rule = try SiteEngineRule(profileID: item.profileID, host: host, engine: .webkit, reason: .protectedMedia)
            Task {
                guard cachedChromiumPage(for: item.id) === page, page.state.navigationID == navigation,
                      page.state.url == url, page.state.lifecycle == .active else { return }
                await switchEngine(of: item, to: .webKit, protectedTransition: ProtectedTransition(rule: rule, url: url))
            }
        } catch { model.showToast("Protected-video routing could not read this profile's preferences.") }
    }

    func engineKind(for tab: SidebarItem) -> BrowserEngineKind {
        // Boaz is Chromium: a window without its Chromium browser never sends a tab to WebKit, and caches nothing.
        guard createChromiumPage != nil else { return enginePages[tab.id]?.kind ?? .chromium }
        if engineRulesRevision != ChromiumEnginePreferences.revision {
            engineRulesRevision = ChromiumEnginePreferences.revision
            cachedEngineRules.removeAll()
        }
        if engineRoutingFailures.contains(tab.id) { return .chromium }
        if let choice = engineChoices[tab.id] { return choice }
        if let live = enginePages[tab.id] { return live.kind }
        if isIncognito { return .chromium }
        guard let store = model.store else {
            engineRoutingFailures.insert(tab.id)
            return .chromium
        }
        do {
            if cachedEngineRules[tab.profileID] == nil {
                try store.seedProtectedMediaRules(profileID: tab.profileID)
                cachedEngineRules[tab.profileID] = try store.siteEngineRules(profileID: tab.profileID)
            }
            let rule = tab.url.flatMap { url in
                SiteEngineRule.matchingRule(for: url, profileID: tab.profileID,
                    rules: SiteEngineRule.effectiveRules(cachedEngineRules[tab.profileID] ?? [], for: url))
            }
            // Boaz is Chromium. Only protected video Chromium can't play opens in WebKit, without asking.
            let choice: BrowserEngineKind = rule?.engine == .webkit && rule?.reason == .protectedMedia ? .webKit : .chromium
            engineChoices[tab.id] = choice
            return choice
        } catch {
            engineRoutingFailures.insert(tab.id)
            return .chromium
        }
    }

    func retryEngineRouting(for tab: SidebarItem) throws -> EnginePage {
        engineRoutingFailures.remove(tab.id)
        if enginePages[tab.id] == nil { engineChoices[tab.id] = nil }
        cachedEngineRules[tab.profileID] = nil
        return try enginePage(for: tab)
    }

    @discardableResult func reportExternalTabs() -> Bool {
        guard createChromiumPage != nil else { return true }
        BurstStages.begin("ExternalTabCount")
        defer { BurstStages.end() }
        let known = engineChoices.compactMap { id, kind in
            kind == .webKit && tab(id)?.deletedAt == nil && tab(id) != nil ? id : nil
        }
        let ids = Set(pages.keys).union(known).union(reservedWebKitTabs).union(pendingEngineSwitches.keys)
        guard ids.count <= Int(UInt32.max) else { return false }
        return updateChromiumExternalTabCount?(UInt32(ids.count)) == true
    }

    /// Moves a page that asked for protected video Chromium can't play into WebKit, without asking.
    private func switchEngine(of tab: SidebarItem, to kind: BrowserEngineKind,
                              protectedTransition: ProtectedTransition) async {
        guard createChromiumPage != nil, pendingEngineSwitches[tab.id] == nil,
              engineKind(for: tab) != kind else { return }
        let original = enginePages[tab.id]
        guard original?.state.lifecycle != .closing, original?.state.lifecycle != .closed else { return }
        let url = original?.state.url ?? tab.url
        if kind == .webKit {
            reservedWebKitTabs.insert(tab.id)
            guard reportExternalTabs() else {
                reservedWebKitTabs.remove(tab.id)
                model.showToast("This page couldn't open its video player.")
                return
            }
        }
        protectedTransitions[tab.id] = protectedTransition
        if let original, original.kind == .chromium {
            pendingEngineSwitches.updateValue(url, forKey: tab.id)
            requestChromiumClose(tab.id, engine: original)
        } else {
            do {
                try original?.close()
                finishUnload(tab.id)
                commitEngineSwitch(tab.id, to: kind, url: url)
            } catch {
                protectedTransitions[tab.id] = nil
                model.showToast("This page couldn't open its video player.")
            }
        }
    }

    private func commitEngineSwitch(_ id: String, to kind: BrowserEngineKind, url: URL?) {
        guard var item = tab(id) else { return }
        engineChoices[id] = kind
        let transition = protectedTransitions.removeValue(forKey: id)
        if let url { item.url = url }
        do {
            _ = try enginePage(for: item)
            if let transition, !isIncognito {
                guard let store = model.store else { throw EnginePageError.unavailable }
                try store.upsertSiteEngineRule(transition.rule)
                ChromiumEnginePreferences.rulesDidChange()
            }
        } catch { model.showToast("This page's video setting could not be saved.") }
        _ = reportExternalTabs()
    }

    /// The profile whose Chromium browser is in front in this window: the current space's, or the private session.
    var chromiumProfileIdentity: EngineProfileIdentity? {
        // A throw in the air belongs to the profile it came from, whose Library this window no longer shows.
        didSet {
            guard chromiumProfileIdentity != oldValue else { return }
            downloadFlights.removeAll()
            if let chromiumProfileIdentity { chromiumProfileShown?(chromiumProfileIdentity) }
        }
    }
    /// The window now shows `profile`, so it can take that profile's throws that no window could.
    @ObservationIgnored var chromiumProfileShown: ((EngineProfileIdentity) -> Void)?
    @ObservationIgnored var chromiumSpaceChanged: (() -> Void)?
    /// A window shows the spaces of every profile, as in Arc, each with its own Chromium browser (its cookies,
    /// extensions and pages), opened the first time one of its spaces shows. This opens `profileID`'s and then
    /// runs `then`, with whether it opened; it returns false, without running it, when that browser is open already.
    @ObservationIgnored var openChromiumProfile: ((_ profileID: String, _ then: @escaping (_ opened: Bool) -> Void) -> Bool)?
    /// The latest action waiting for a profile's browser (`awaitsChromiumProfile`); earlier ones give way to it.
    @ObservationIgnored private var awaitedChromiumProfile: UUID?

    /// Whether `action` waits for `profileID`'s Chromium browser to open. A later switch replaces one still waiting.
    private func awaitsChromiumProfile(_ profileID: String?, _ action: @escaping () -> Void) -> Bool {
        let id = profileID ?? "default"
        let token = UUID()
        awaitedChromiumProfile = nil
        guard openChromiumProfile?(id, { [weak self] opened in
            guard let self, awaitedChromiumProfile == token else { return }
            awaitedChromiumProfile = nil
            if opened { action() }
        }) == true else { return false }
        awaitedChromiumProfile = token
        return true
    }
    /// Live Chromium pages of profiles other than `profile`. Like WebKit pages, they keep its browser open when
    /// its own last page closes.
    func chromiumPageCount(outside profile: EngineProfileIdentity) -> Int {
        enginePages.values.filter { $0.kind == .chromium && $0.profile != profile && $0.state.lifecycle != .closed }.count
    }
    var chromiumExtensions: ChromiumExtensionActionsModel?
    @ObservationIgnored var createChromiumPage: ((SidebarItem) throws -> EnginePage)?
    @ObservationIgnored var chromiumAddressField: NSTextField?
    @ObservationIgnored private var applyingChromiumActivation = false
    @ObservationIgnored var activateChromiumPage: ((EnginePage) -> Void)?
    @ObservationIgnored var chromiumLayoutChanged: (() -> Void)?
    func cachedChromiumPage(for tabID: String) -> ChromiumEnginePageAdapter? {
        enginePages[tabID]?.adapter as? ChromiumEnginePageAdapter
    }
    func adoptChromiumPage(_ page: EnginePage, active: Bool) throws {
        guard let adapter = page.adapter as? ChromiumEnginePageAdapter,
              !isIncognito || page.profile == chromiumProfileIdentity,
              page.profile.isPrivate == isIncognito else { throw EnginePageError.invalidRequest }
        if let existing = enginePages.first(where: {
            ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == adapter.handle
        }) {
            if active, let item = tab(existing.key) { activate(item) }
            return
        }
        // A page Chromium opened (a middle-click, ⌘-click or target=_blank link) goes right below the tab it came from.
        let item: SidebarItem
        let title = page.state.title.isEmpty ? page.state.url?.host() : page.state.title
        if isIncognito {
            let slot = incognitoSlot(below: activeTab)
            item = SidebarItem(id: UUID().uuidString, spaceID: nil, profileID: "incognito", parentID: nil,
                kind: .tab, title: title, url: page.state.url, position: slot.position, lastActiveAt: .now)
            incognitoTabs.insert(item, at: slot.index)
        } else {
            // Site rules never apply to a tab a page opens: it stays in this space (only links from other apps are routed).
            guard let space = model.sidebar.spaces.first(where: {
                $0.id == spaceID && $0.profileID == page.profile.id
            }) ?? model.sidebar.spaces.first(where: { $0.profileID == page.profile.id }),
                  let box = model.sidebar.container(.unpinned, in: space.id) else {
                throw EnginePageError.unavailable
            }
            item = SidebarItem(id: UUID().uuidString, spaceID: space.id, profileID: space.profileID,
                parentID: box.id, kind: .tab, title: title, url: page.state.url,
                position: model.newTabPosition(in: box.id, below: activeTab),
                lastActiveAt: .now, deviceID: model.deviceID)
            model.commit(item)
        }
        enginePages[item.id] = page
        reportExternalTabs()
        recency.removeAll { $0 == item.id }
        recency.append(item.id)
        if active { activate(item) }
        closeIdlePages()
    }
    @ObservationIgnored private var chromiumScrollDocuments: [String: UInt64] = [:]
    @ObservationIgnored private var chromiumFaviconDocuments: [String: String] = [:]
    /// The document each tab's last history visit was recorded for (`recordChromiumVisit`).
    @ObservationIgnored private var chromiumVisitDocuments: [String: String] = [:]
    @ObservationIgnored private var chromiumScrollTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingChromiumCloses: [String: SidebarItem] = [:]
    @ObservationIgnored private var pendingChromiumUnloads: Set<String> = []
    /// Pages past `maxLivePages`, frozen rather than closed; they close past `maxResidentPages` or when memory runs low.
    @ObservationIgnored private var frozenChromiumPages: Set<String> = []
    @ObservationIgnored private var memoryPressure: DispatchSourceMemoryPressure?
    @ObservationIgnored private var memoryPressureCloses: Task<Void, Never>?
    /// A saved page shown over its tab's page while it reloads (`showChromiumSnapshot`): the address it shows, and its
    /// file, taken for this showing only (`TabSnapshots.claimArchive`).
    struct ChromiumSnapshot {
        let page: ChromiumEnginePageAdapter
        let url: URL
        let file: URL
    }
    private(set) var chromiumSnapshots: [String: ChromiumSnapshot] = [:]
    /// The page just created for each tab, whose first load is the saved page's one chance to show, and whether that
    /// load has started.
    @ObservationIgnored private var chromiumSnapshotPages: [String: (page: BoazHostPage, loading: Bool)] = [:]
    #endif
    @ObservationIgnored private var recency: [String] = []
    @ObservationIgnored private var isClosingIdlePages = false
    /// Tabs whose title is cooling down after a save, and whether it changed again meanwhile (`didChangeTitle`).
    @ObservationIgnored private var titleCooldowns: [String: Bool] = [:]
    /// Each tab's address as last saved, which a load in flight hasn't replaced yet.
    @ObservationIgnored private var savedURLs: [String: URL] = [:]
    @ObservationIgnored private var lastTabPerSpace: [String: String] = [:]
    /// The peek's router, which becomes its tab's when the peek is promoted.
    @ObservationIgnored private var peekRouter: (page: ObjectIdentifier, target: NavigationRouter.Target)?
    @ObservationIgnored private let privateStore: WKWebsiteDataStore?
    @ObservationIgnored private var keyObserver: NSObjectProtocol?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var occlusionObserver: NSObjectProtocol?
    @ObservationIgnored private var windowIsVisible = true
    @ObservationIgnored private var typeAheadMonitor: Any?
    @ObservationIgnored private var sidebarKeyMonitor: Any?
    /// What was typed after the command bar opened but before its field had the keyboard.
    @ObservationIgnored private var typeAhead = ""
    @ObservationIgnored private var typeAheadSubmits = false
    @ObservationIgnored private var typeAheadClears = false
    /// Where each tab's page was last read (`PageState`): the Mac's, or this Incognito window's own, in memory.
    @ObservationIgnored private let pageStates: PageState.Store
    /// States waiting for their tab's page to finish loading (`pageDidFinishLoading`).
    @ObservationIgnored private var pendingRestores: [String: PageState] = [:]
    /// Favorites and pinned tabs that Remove sends to the Archive once their page closes (`finishClose`). A close
    /// that's cancelled or fails leaves them where they were.
    @ObservationIgnored private var pendingRemovals: Set<String> = []
    private let maxLivePages = 10
    #if BOAZ_CHROMIUM
    /// A frozen page keeps its memory: 30 Wikipedia articles measured 3.6 GB across Boaz's processes (~110 MB each).
    /// Pages stay resident up to a fifth of the Mac's memory at that size, never fewer than 20 (67 on 36 GB): past
    /// the limit a page closes and reloads when you come back. Memory pressure still closes frozen pages earlier.
    private let maxResidentPages = max(20, Int(ProcessInfo.processInfo.physicalMemory / 5 / (110 << 20)))
    #endif

    init(incognito: Bool) {
        isIncognito = incognito
        privateStore = incognito ? .nonPersistent() : nil
        pageStates = incognito ? PageState.Store() : MacModel.shared.pageStates
    }

    isolated deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let typeAheadMonitor { NSEvent.removeMonitor(typeAheadMonitor) }
        if let sidebarKeyMonitor { NSEvent.removeMonitor(sidebarKeyMonitor) }
        #if BOAZ_CHROMIUM
        memoryPressure?.cancel()
        #endif
    }

    // MARK: Window

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.tabbingMode = .disallowed
        if let size = UITestMode.windowSize { DispatchQueue.main.async { window.setContentSize(size) } }
        updateTrafficLights()
        if !isIncognito { model.lastActiveBrowser = self }
        #if !BOAZ_CHROMIUM
        Extensions.shared.didOpenWindow(self)
        #endif
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isIncognito else { return }
                self.model.lastActiveBrowser = self
                #if !BOAZ_CHROMIUM
                Extensions.shared.didFocusWindow(self)
                #endif
            }
        }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                #if BOAZ_CHROMIUM
                self.chromiumPeekTask?.cancel()
                self.queuedChromiumPeek = nil
                self.chromiumPreviews.removeAll()
                #endif
                self.windowWillCloseForPictureInPicture()
                self.model.windowWillClose(self)
                #if !BOAZ_CHROMIUM
                Extensions.shared.didCloseWindow(self)
                #endif
            }
        }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowVisibilityChanged() }
        }
        model.register(self)
        watchWindowShortcuts()
    }

    /// The sidebar's shortcut, taken before the key reaches the focused view or the menu bar, so it folds the
    /// sidebar wherever the keyboard focus is, a web page included. Close Tab too (the Chromium window takes its own):
    /// on the SwiftUI menu bar its key can land on the system's Close item instead, which closes the whole window.
    private func watchWindowShortcuts() {
        guard sidebarKeyMonitor == nil else { return }
        sidebarKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil
                else { return false }
                let bindings = self.model.keyBindings
                // Held down, each acts once; the repeats are swallowed so the menu doesn't act again.
                if bindings.shortcut(.toggleSidebar)?.matches(event) == true {
                    if !event.isARepeat { self.toggleSidebar() }
                    return true
                }
                #if !BOAZ_CHROMIUM
                if bindings.shortcut(.closeTab)?.matches(event) == true {
                    if !event.isARepeat { self.closeActive() }
                    return true
                }
                #endif
                return false
            }
            return handled ? nil : event
        }
    }

    /// Arc hides the traffic lights with the sidebar; they come back while the sidebar peeks.
    private func updateTrafficLights() {
        let hidden = !(sidebarVisible || sidebarPeeking)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.isHidden = hidden
        }
    }

    func toggleSidebar() {
        withMotion(.standard) {
            sidebarVisible.toggle()
            sidebarPeeking = false
        }
    }

    // MARK: Reads

    var spaceID: String? { model.space(currentSpaceID)?.id ?? model.sidebar.spaces.first?.id }
    var currentSpace: Space? {
        guard var space = model.space(spaceID) else { return nil }
        if let themePreview, space.id == spaceEditor?.spaceID { space.themeJSON = themePreview }
        return space
    }

    func tab(_ id: String?) -> SidebarItem? {
        guard let id else { return nil }
        return incognitoTabs.first { $0.id == id } ?? model.item(id)
    }

    var activeTab: SidebarItem? { tab(activeTabID) }

    /// Whether Ask runs here: Apple Intelligence is ready, "Show AI features" is on, and the window isn't Incognito.
    var canAsk: Bool {
        // The UI suite's Ask fixture (`BOAZ_UITEST_ASK`) answers without Apple Intelligence; Incognito still never asks.
        if UITestMode.askFixture != nil { return !isIncognito }
        let shown = UserDefaults.standard.object(forKey: AIFeatures.preferenceKey) as? Bool ?? true
        return !isIncognito && !UITestMode.isActive && shown && AIFeatures.status == .available
    }

    /// The current space's Ask conversation; nil wherever Ask doesn't run (`canAsk`).
    func askConversation() -> AskConversation? {
        guard canAsk else {
            dropAskConversations()
            return nil
        }
        guard let spaceID else { return nil }
        if let conversation = askConversations[spaceID] { return conversation }
        let conversation = AskConversation(spaceID: spaceID, browser: self)
        askConversations[spaceID] = conversation
        return conversation
    }

    /// "Show AI features" turned off: every transcript in this window is forgotten, and a turn still running opens
    /// nothing.
    func dropAskConversations() {
        for conversation in askConversations.values { conversation.cancel() }
        askConversations.removeAll()
    }

    /// Whether a switch to another profile's space is waiting for that profile's Chromium browser to open.
    var awaitsProfileSwitch: Bool {
        #if BOAZ_CHROMIUM
        awaitedChromiumProfile != nil
        #else
        false
        #endif
    }

    @ObservationIgnored private var handoff: NSUserActivity?
    /// Handoff: this window's page shows on the user's iPhone (in Boaz there, or its default browser). A normal tab's
    /// web page only; never Incognito, never history (must-have 11).
    func advertiseHandoff() {
        guard !isIncognito, activeFailure == nil, let url = activeURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            handoff?.invalidate()
            handoff = nil
            return
        }
        let activity = handoff ?? NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url
        activity.title = activeTab?.title ?? url.host()
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.becomeCurrent()
        handoff = activity
    }
    var activePage: WebPage? {
        #if BOAZ_CHROMIUM
        // Only a page already open in WebKit (protected video); reading this never opens one.
        guard activeEnginePage?.kind == .webKit, let activeTabID else { return nil }
        return pages[activeTabID]
        #else
        return activeTab.map(page(for:))
        #endif
    }
    /// The address that failed while the tab shows why; otherwise the page's address, or the tab's while the page has
    /// none of its own.
    var activeURL: URL? {
        if let failed = activeFailure?.url { return failed }
        if let activeTabID, let url = enginePages[activeTabID]?.state.url, url.absoluteString != "about:blank" {
            return url
        }
        return activePage?.url.flatMap { $0.absoluteString == "about:blank" ? nil : $0 } ?? activeTab?.url
    }

    var activeFailure: LoadFailure? { activeTabID.flatMap { loadFailures[$0] } }

    /// The full address shown above `tab`'s page when it matches its space's "Show the full address" pattern.
    func fullAddress(of tab: SidebarItem) -> URL? {
        guard !isIncognito, let space = currentSpace,
              let pattern = model.fullAddressPattern(in: space) else { return nil }
        let url: URL?
        if tab.id == activeTabID {
            url = activeURL
        } else if let failed = loadFailures[tab.id]?.url {
            url = failed
        } else if let page = enginePages[tab.id]?.state.url, page.absoluteString != "about:blank" {
            url = page
        } else {
            url = tab.url
        }
        return url.flatMap { SpaceFullAddress.matches(pattern, $0) ? $0 : nil }
    }

    /// Only a page that loaded over HTTPS: a failed load has no certificate to vouch for, and the previous page's
    /// certificate isn't this address's.
    var activeIsSecure: Bool {
        activeFailure == nil && activeURL?.scheme == "https" && activePage?.serverTrust != nil
    }

    func isPrivate(_ tab: SidebarItem) -> Bool { isIncognito && incognitoTabs.contains { $0.id == tab.id } }

    /// Tabs the window cycles through with ⌃Tab.
    var cycleTabs: [SidebarItem] {
        if isIncognito { return incognitoTabs }
        return currentSpace.map(model.visibleTabs(in:)) ?? []
    }

    // MARK: Pages

    func page(for tab: SidebarItem) -> WebPage {
        recency.removeAll { $0 == tab.id }
        recency.append(tab.id)
        if let page = pages[tab.id] { return page }
        if loadFailures[tab.id] != nil { loadFailures[tab.id] = nil }
        let page = makePage(profileID: tab.profileID, context: .tab(tab.id), loading: tab.url)
        pages[tab.id] = page
        enginePages[tab.id] = wrapPage(page, profileID: tab.profileID)
        // Unloaded past `maxLivePages`, or after a relaunch: back to where it was.
        if let state = pageStates[tab.id], tab.url?.isSamePage(as: state.url) == true { pendingRestores[tab.id] = state }
        closeIdlePages()
        return page
    }

    /// Over the limit, the least recently used pages close, except those in view and those playing, recording or in
    /// full screen: music in a background tab keeps playing however many tabs open after it.
    private func closeIdlePages() {
        #if BOAZ_CHROMIUM
        if createChromiumPage != nil {
            guard !isClosingIdlePages else { return }
            isClosingIdlePages = true
            Task {
                defer { isClosingIdlePages = false }
                for id in recency {
                    let live = enginePages.values.filter { $0.state.lifecycle != .closed }.count
                    let resident = live - pendingChromiumUnloads.count
                    guard resident - frozenChromiumPages.count > maxLivePages || resident > maxResidentPages else { break }
                    guard !pagesInView.contains(id), !pendingChromiumUnloads.contains(id),
                          pendingEngineSwitches[id] == nil, let engine = enginePages[id] else { continue }
                    if let page = engine.adapter as? ChromiumEnginePageAdapter {
                        guard !page.isBusyForResidency else { continue }
                        // Past the budget a page freezes instead of closing: coming back to it is instant and exact.
                        if frozenChromiumPages.contains(id) {
                            if resident > maxResidentPages { requestChromiumClose(id, engine: engine, automatic: true) }
                        } else if !page.state.isLoading, (try? page.setFrozen(true)) != nil {
                            frozenChromiumPages.insert(id)
                            watchMemoryPressure()
                        }
                    } else if let page = pages[id] {
                        guard !(await PageResidency.isBusy(page)), !pagesInView.contains(id),
                              enginePages[id] === engine, pages[id] === page else { continue }
                        await rememberPageState(id)
                        guard !pagesInView.contains(id), enginePages[id] === engine,
                              !(await PageResidency.isBusy(page)), !pagesInView.contains(id),
                              enginePages[id] === engine else { continue }
                        finishUnload(id)
                    }
                }
            }
            return
        }
        #endif
        guard pages.count > maxLivePages, !isClosingIdlePages else { return }
        isClosingIdlePages = true
        Task {
            let close = await PageResidency.pagesToClose(recency: recency, pages: pages, limit: maxLivePages,
                                                         keeping: pagesInView)
            for id in close where !pagesInView.contains(id) {
                recency.removeAll { $0 == id }
                pages[id] = nil
                enginePages[id] = nil
                devTools.drop(id)
            }
            isClosingIdlePages = false
        }
    }

    #if BOAZ_CHROMIUM
    /// Reapply the live-page limit when view selection thaws a cached page. A view change does not run
    /// the resident-page eviction policy or unload WebKit pages.
    private func scheduleChromiumIdleFreeze() {
        guard createChromiumPage != nil else { return }
        // The window queues its native layout first; wait for the outgoing page to be hidden.
        DispatchQueue.main.async { [weak self] in self?.freezeIdleChromiumPages() }
    }

    private func freezeIdleChromiumPages() {
        guard createChromiumPage != nil else { return }
        let live = enginePages.lazy.filter { id, engine in
            engine.kind == .chromium && engine.state.lifecycle != .closed && !self.pendingChromiumUnloads.contains(id)
                && !self.frozenChromiumPages.contains(id)
        }.count
        ChromiumIdleFreeze.apply(recency: recency, liveCount: live, limit: maxLivePages, inView: pagesInView) { id in
            guard !pendingChromiumUnloads.contains(id), pendingEngineSwitches[id] == nil,
                  !frozenChromiumPages.contains(id), let page = cachedChromiumPage(for: id),
                  !page.state.isLoading, !page.isBusyForResidency, (try? page.setFrozen(true)) != nil else { return false }
            frozenChromiumPages.insert(id)
            watchMemoryPressure()
            return true
        }
    }

    /// When memory runs low, frozen pages close, oldest first. On a warning half of them close one at a time, each
    /// leaving its saved page behind (`saveChromiumArchive`); on a critical warning all close at once, unsaved, since
    /// saving a page takes memory.
    private func watchMemoryPressure() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.closeFrozenPages() }
        }
        source.resume()
        memoryPressure = source
    }

    private func closeFrozenPages() {
        guard let event = memoryPressure?.data else { return }
        let frozen = recency.filter { frozenChromiumPages.contains($0) }
        if event.contains(.critical) {
            for id in frozen where !pagesInView.contains(id) {
                if let engine = enginePages[id] { requestChromiumClose(id, engine: engine, automatic: true, archive: false) }
            }
            return
        }
        guard memoryPressureCloses == nil else { return }
        memoryPressureCloses = Task {
            defer { memoryPressureCloses = nil }
            for id in frozen.prefix((frozen.count + 1) / 2) {
                guard frozenChromiumPages.contains(id), !pagesInView.contains(id), let engine = enginePages[id],
                      let close = requestChromiumClose(id, engine: engine, automatic: true) else { continue }
                await close.value
            }
        }
    }
    #endif

    private var pagesInView: Set<String> { Self.pagesInView(activeTabID, split) }
    /// Whether the window, visible on screen, shows this tab's page: the active tab, or either side of a split.
    func isInView(_ tabID: String) -> Bool { windowIsVisible && pagesInView.contains(tabID) }
    private static func pagesInView(_ active: String?, _ split: Split?) -> Set<String> {
        Set([split?.leading, split?.trailing, active].compactMap(\.self))
    }

    // MARK: Site colors

    /// A page settled: a new document's colors are read, starting from the colors its page or site had before (or the
    /// page card's, until it's read), and a new title on the same document (a single-page app's route) reads them
    /// again. Pages have no live channel for their colors on the Mac, so they're read when a page settles, comes into
    /// view (`pagesInViewChanged`) or the appearance changes (`appearanceChanged`).
    private func followSiteEdges(_ id: String, document: String, title: String, url: URL?, isPrivate: Bool,
                                 painted: Bool) {
        let last = siteEdgeDocuments[id]
        if last?.document != document {
            siteEdgeHolds.removeValue(forKey: id)?.cancel()
            if let cached = isPrivate ? nil : SiteEdges.cached(for: url) {
                siteEdges[id] = cached
            } else if siteEdges[id] != nil {
                // Held for a moment, so a reading that arrives right away doesn't pass through the page card's color.
                // The row's ink and the selection both read this, so they never disagree about the fill.
                siteEdgeHolds[id] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    siteEdgeHolds[id] = nil
                    siteEdges[id] = nil
                }
            }
        }
        // An unpainted page is read on its next event.
        guard painted, last?.document != document || last?.title != title else { return }
        siteEdgeDocuments[id] = (document, title)
        sampleSiteEdges(id)
    }

    /// A WebKit page settled (`newLoad`: a load finished, a reload of the same address included) or changed its title.
    private func followWebKitSiteEdges(_ id: String, page: WebPage, newLoad: Bool) {
        guard !page.isLoading else { return }
        if newLoad { webKitLoads[id, default: 0] += 1 }
        followSiteEdges(id, document: "\(ObjectIdentifier(page)):\(webKitLoads[id] ?? 0):\(page.url?.absoluteString ?? "")",
                        title: page.title, url: page.url, isPrivate: isIncognito, painted: true)
    }

    private func seedSiteEdges(_ id: String) {
        guard siteEdges[id] == nil, let tab = tab(id), !isPrivate(tab) else { return }
        #if BOAZ_CHROMIUM
        let url = cachedChromiumPage(for: id)?.state.url ?? pages[id]?.url ?? tab.url
        #else
        let url = pages[id]?.url ?? tab.url
        #endif
        if let cached = SiteEdges.cached(for: url) { siteEdges[id] = cached }
    }

    /// Reads a tab's page colors. Remembered for the next visit, except Incognito's.
    private func sampleSiteEdges(_ id: String, after delay: Duration = .zero) {
        siteEdgeTasks[id]?.cancel()
        siteEdgeTasks[id] = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            let document = self?.siteEdgeDocuments[id]?.document
            let reading = await self?.readSiteEdges(id)
            guard !Task.isCancelled, let self else { return }
            guard let reading else {
                // Not read (no viewport yet, a refused script): the page's next event tries again.
                if siteEdgeDocuments[id]?.document == document { siteEdgeDocuments[id]?.title = nil }
                return
            }
            siteEdgeTasks[id] = nil
            siteEdgeHolds.removeValue(forKey: id)?.cancel()
            if !reading.isPrivate { SiteEdges.remember(reading.edges, for: reading.url) }
            if siteEdges[id] != reading.edges { siteEdges[id] = reading.edges }
        }
    }

    private func readSiteEdges(_ id: String) async -> (edges: SiteEdges, url: URL, isPrivate: Bool)? {
        #if BOAZ_CHROMIUM
        if let page = cachedChromiumPage(for: id) {
            guard let url = page.state.url, let edges = await ChromiumPageServices.sampleSiteEdges(from: page),
                  cachedChromiumPage(for: id) === page, page.state.url == url else { return nil }
            return (edges, url, page.profile.isPrivate)
        }
        #endif
        guard let page = pages[id], !page.isLoading, let url = page.url,
              let value = try? await page.callJavaScript(SiteEdges.sampler + "\n" + SiteEdges.macSample,
                                                         contentWorld: .defaultClient),
              pages[id] === page, !page.isLoading, page.url == url,
              let edges = SiteEdges((value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? [])
        else { return nil }
        return (edges, url, isIncognito)
    }

    private func clearSiteEdges(_ id: String) {
        siteEdgeTasks.removeValue(forKey: id)?.cancel()
        siteEdgeHolds.removeValue(forKey: id)?.cancel()
        siteEdgeDocuments[id] = nil
        webKitLoads[id] = nil
        siteEdges[id] = nil
    }

    /// The system appearance changed: pages that follow it repaint, so the pages in view are read again once they
    /// have.
    func appearanceChanged() {
        for id in pagesInView { sampleSiteEdges(id, after: .milliseconds(500)) }
    }

    // MARK: Picture in Picture

    /// A video still playing in a tab the window stops showing floats in Picture in Picture; one Boaz floated returns
    /// to its tab when the tab shows again. Moving between the tabs of a split keeps both in view, so nothing floats.
    private func pagesInViewChanged(from previous: Set<String>) {
        guard windowIsVisible else { return }
        let now = pagesInView
        #if BOAZ_CHROMIUM
        for id in previous.subtracting(now) {
            closeChromiumSnapshot(id)
            Task { await rememberChromiumPageState(id) }
        }
        // Showing a frozen page thaws it.
        frozenChromiumPages.subtract(now)
        for id in now.subtracting(previous) {
            if let page = cachedChromiumPage(for: id) {
                recency.removeAll { $0 == id }
                recency.append(id)
                Task { try? await PageState.returnToPlace(page) }
                // A page that settled out of view wasn't read; coming into view starts its dwell.
                let state = page.state
                if state.lifecycle == .active, !state.isLoading, state.loadFailure == nil, !page.profile.isPrivate {
                    PageMemoryCapture.shared.pageSettled(tabID: id, page: page, in: self)
                }
            }
        }
        #endif
        for id in previous.subtracting(now) { pictureInPicture(id)?.floatOnLeaving() }
        for id in now.subtracting(previous) { pictureInPicture(id)?.returnFromLeaving() }
        // A hidden page may have changed its colors; until it's read again, a site seen before shows its colors.
        for id in now.subtracting(previous) {
            seedSiteEdges(id)
            sampleSiteEdges(id)
        }
    }

    /// The window was hidden, minimized or left behind on another desktop, or came back: its videos float or return.
    private func windowVisibilityChanged() {
        guard let window else { return }
        let visible = window.occlusionState.contains(.visible) && !window.isMiniaturized
        guard visible != windowIsVisible else { return }
        windowIsVisible = visible
        for id in pagesInView {
            if visible { pictureInPicture(id)?.returnFromLeaving() } else { pictureInPicture(id)?.floatOnLeaving() }
        }
    }

    /// A closing window's videos go with it: none floats as it orders out.
    private func windowWillCloseForPictureInPicture() {
        windowIsVisible = false
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        for id in pages.keys { pictureInPicture(id)?.detach() }
    }

    private func pictureInPicture(_ tabID: String) -> PictureInPicture? {
        pages[tabID].flatMap(PictureInPicture.controller(of:))
    }

    /// Floats the active tab's video, or brings it back.
    func togglePictureInPicture() {
        #if BOAZ_CHROMIUM
        if let page = activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
            do { try page.togglePictureInPicture() }
            catch { model.showToast("Picture in Picture is unavailable for this page.") }
            return
        }
        #endif
        activePage.flatMap(PictureInPicture.controller(of:))?.toggle()
    }

    /// The user brought a floating video back from its window: its window and tab come forward.
    private func showTabReturningFromPictureInPicture(_ id: String) {
        guard let tab = tab(id), let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if !pagesInView.contains(id) { activate(tab) }
    }

    func existingPage(for tabID: String) -> WebPage? { pages[tabID] }

    /// Read only what this window already holds. Do not ask either engine to resolve or load a tab.
    func resumeCandidate(_ tab: SidebarItem) -> NewTabResumePolicy.Candidate {
        var url: URL?
        if !isIncognito, tab.kind == .tab, tab.deletedAt == nil, let space = currentSpace,
           tab.spaceID == space.id, tab.profileID == space.profileID,
           tab.deviceID == nil || tab.deviceID == model.deviceID,
           let page = enginePages[tab.id], !page.profile.isPrivate, page.profile.id == space.profileID,
           loadFailures[tab.id] == nil {
            let state = page.state
            if state.lifecycle == .active, !state.isLoading, !state.awaitingPaint, state.loadFailure == nil {
                #if BOAZ_CHROMIUM
                if !pendingChromiumUnloads.contains(tab.id), pendingChromiumCloses[tab.id] == nil,
                   pendingEngineSwitches[tab.id] == nil, chromiumProfileIdentity?.id == space.profileID {
                    url = state.url
                }
                #else
                url = state.url
                #endif
            }
        }
        return .init(tabID: tab.id, spaceID: tab.spaceID, profileID: tab.profileID, url: url, hasResidentPage: url != nil)
    }

    /// Whether this window shows the tab or keeps its page loaded.
    func hasOpenPage(_ tabID: String) -> Bool {
        pages[tabID] != nil || enginePages[tabID] != nil || activeTabID == tabID || split?.contains(tabID) == true
    }

    func enginePage(for tab: SidebarItem) throws -> EnginePage {
        #if BOAZ_CHROMIUM
        _ = engineKind(for: tab)
        guard !engineRoutingFailures.contains(tab.id) else { throw EnginePageError.unavailable }
        #endif
        if let engine = enginePages[tab.id] {
            recency.removeAll { $0 == tab.id }
            recency.append(tab.id)
            return engine
        }
        #if BOAZ_CHROMIUM
        if engineKind(for: tab) == .chromium {
            // A window whose Chromium browser is gone (or not there yet) opens nothing: never a WebKit page instead.
            guard let createChromiumPage else { throw EnginePageError.unavailable }
            let engine = try createChromiumPage(tab)
            enginePages[tab.id] = engine
            if !isPrivate(tab), let page = engine.adapter as? ChromiumEnginePageAdapter {
                chromiumSnapshotPages[tab.id] = (page.handle, false)
            }
            reportExternalTabs()
            recency.removeAll { $0 == tab.id }
            recency.append(tab.id)
            if let saved = pageStates[tab.id], saved.url == tab.url { pendingRestores[tab.id] = saved }
            if !applyingChromiumActivation, activeTabID == tab.id { activateChromiumPage?(engine) }
            chromiumLayoutChanged?()
            closeIdlePages()
            return engine
        }
        reservedWebKitTabs.insert(tab.id)
        guard reportExternalTabs() else {
            reservedWebKitTabs.remove(tab.id)
            throw EnginePageError.unavailable
        }
        #endif
        let page = page(for: tab)
        let engine = wrapPage(page, profileID: tab.profileID)
        enginePages[tab.id] = engine
        return engine
    }

    private func wrapPage(_ page: WebPage, profileID: String?) -> EnginePage {
        let profile = EngineProfileIdentity(id: isIncognito ? privateEngineProfileID : (profileID ?? "default"),
                                            isPrivate: isIncognito)
        return EnginePage(adapter: WebKitEnginePageAdapter(page: page, profile: profile))
    }

    private func navigateEngine(_ operation: (EnginePage) throws -> Void) {
        guard let tab = activeTab else { return }
        do { try operation(try enginePage(for: tab)) }
        catch { model.showToast(error.localizedDescription) }
    }

    func makePage(profileID: String?, context: NavigationRouter.Context, loading url: URL? = nil) -> WebPage {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = dataStore(profileID: profileID)
        #if !BOAZ_CHROMIUM
        if !isIncognito { configuration.webExtensionController = Extensions.shared.controller(profileID: profileID) }
        #endif
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        model.applyContentBlocking(to: &configuration)
        if case .tab(let id) = context {
            PageState.install(in: &configuration) { [weak self] state in self?.pageDidSettle(state, tabID: id) }
            PasswordAutofill.shared.install(in: &configuration, tabID: id, offersToSave: !isIncognito)
        }
        let pictureInPicture = PictureInPicture.install(in: &configuration)
        let router = NavigationRouter(browser: self, context: context)
        let page = WebPage(configuration: configuration, navigationDecider: router, dialogPresenter: MacDialogs())
        if case .peek = context { peekRouter = (ObjectIdentifier(page), router.target) }
        pictureInPicture.attach(page)
        SiteStyles.shared.attach(page, controller: configuration.userContentController, profileID: profileID)
        if case .tab(let id) = context {
            pictureInPicture.onRestore = { [weak self] in self?.showTabReturningFromPictureInPicture(id) }
        }
        // Inspect Element in the page's context menu, and Safari's Develop menu for the page.
        page.isInspectable = true
        if let url {
            // A tab's first load starts before its pane watches the page, so its failure is caught here.
            model.load(url, in: page, configuration: configuration) { [weak self, weak page] failure in
                if case .tab(let id) = context, let page, self?.pages[id] === page { self?.loadFailures[id] = failure }
            }
        }
        return page
    }

    func dataStore(profileID: String?) -> WKWebsiteDataStore {
        privateStore ?? profileID.map(model.dataStore(for:)) ?? .default()
    }

    /// Saves `url` to ~/Downloads using the cookies of the page it came from.
    func download(_ url: URL, context: NavigationRouter.Context) {
        let profileID: String? = switch context {
        case .tab(let id): tab(id)?.profileID
        case .peek: currentSpace?.profileID
        }
        PageDownloads.start(url, store: dataStore(profileID: profileID))
    }

    func unload(_ tabID: String) {
        #if BOAZ_CHROMIUM
        if let engine = enginePages[tabID], engine.kind == .chromium {
            requestChromiumClose(tabID, engine: engine)
            return
        }
        #endif
        finishUnload(tabID)
    }

    private func finishUnload(_ tabID: String) {
        chromiumPinnedLandings[tabID] = nil
        pictureInPicture(tabID)?.detach()
        pages[tabID] = nil
        enginePages[tabID] = nil
        #if BOAZ_CHROMIUM
        reservedWebKitTabs.remove(tabID)
        _ = reportExternalTabs()
        chromiumScrollTasks.removeValue(forKey: tabID)?.cancel()
        chromiumScrollDocuments[tabID] = nil
        chromiumFaviconDocuments[tabID] = nil
        chromiumVisitDocuments[tabID] = nil
        pendingRestores[tabID] = nil
        frozenChromiumPages.remove(tabID)
        chromiumSnapshotPages[tabID] = nil
        closeChromiumSnapshot(tabID)
        chromiumLayoutChanged?()
        #endif
        loadFailures[tabID] = nil
        clearSiteEdges(tabID)
        devTools.drop(tabID)
        savedURLs[tabID] = nil
        recency.removeAll { $0 == tabID }
    }

    /// Unloads every page whose tab is gone from the library.
    func unloadPagesWithoutTabs() {
        Set(pages.keys).union(enginePages.keys).filter { tab($0) == nil }.forEach(unload)
    }

    /// Whether a pinned tab's page has browsed away from where it was pinned.
    func hasWandered(_ tab: SidebarItem) -> Bool {
        guard model.isPinned(tab) else { return false }
        if let engine = enginePages[tab.id], engine.kind == .chromium {
            let landing = chromiumPinnedLandings[tab.id]
            return PinnedAnchor.hasWandered(current: engine.state.url, saved: tab.url,
                landing: landing?.pageID == engine.id ? landing?.url : nil)
        }
        guard let page = pages[tab.id] else { return false }
        return PinnedAnchor.hasWandered(page, from: tab.url)
    }

    func returnToPinnedPage(_ tab: SidebarItem) {
        guard let url = tab.url else { return }
        activate(tab)
        do { try enginePage(for: tab).navigate(to: url) }
        catch { model.showToast(error.localizedDescription) }
    }

    /// Pins or unpins; unpinning keeps the tab where its page is now, not where it was pinned.
    func togglePin(_ tab: SidebarItem) {
        let unpinning = model.isPinned(tab) && !model.isFavorite(tab)
        model.togglePin(tab)
        if unpinning {
            if let engine = enginePages[tab.id], engine.kind == .chromium {
                model.didNavigate(tab.id, url: engine.state.url, title: engine.state.title)
            } else if let page = pages[tab.id] {
                model.didNavigate(tab.id, url: page.url, title: page.title)
            }
        }
    }

    /// A favorite or pinned tab, except one a live folder lists: its next refresh would bring it back.
    func canRemove(_ tab: SidebarItem) -> Bool {
        model.isPinned(tab) && model.item(tab.parentID)?.liveSource == nil
    }

    /// Takes a favorite or pinned tab off the sidebar once its page closes. It goes to the Archive as a closed Today
    /// tab does, so Undo and ⌘⇧T bring it back where it was.
    func remove(_ tab: SidebarItem) {
        guard canRemove(tab) else { return }
        // A shared pin's live page may be in another window: that window closes it, so its beforeunload can keep it.
        let owner = enginePages[tab.id] != nil ? self : model.openBrowsers.first { $0.enginePages[tab.id] != nil } ?? self
        owner.pendingRemovals.insert(tab.id)
        owner.close(tab)
    }

    // MARK: Tabs

    #if BOAZ_CHROMIUM
    func activateChromiumPageFromEngine(_ handle: BoazHostPage) {
        // A page closing behind a switch to another profile makes Chromium pick a neighbor; the switch still goes ahead.
        if awaitsProfileSwitch { return }
        if let activeTabID, pendingEngineSwitches.keys.contains(activeTabID) { return }
        // The open tab's own page is on its way, and takes over from the one Chromium still shows.
        if let activeTab, enginePages[activeTab.id] == nil, !engineRoutingFailures.contains(activeTab.id) { return }
        guard let entry = enginePages.first(where: {
            ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == handle
        }), activeTabID != entry.key, let tab = tab(entry.key) else { return }
        applyingChromiumActivation = true
        defer { applyingChromiumActivation = false }
        activate(tab)
    }
    #endif

    /// `space`: where a tab in no space (a favorite) shows; nil keeps the current one.
    func activate(_ tab: SidebarItem, in space: String? = nil) {
        guard tab.kind == .tab else { return }
        #if BOAZ_CHROMIUM
        if !isPrivate(tab), awaitsChromiumProfile(tab.profileID, { [weak self] in self?.activate(tab, in: space) }) { return }
        #endif
        PerformanceSignposts.untilDrawn("TabSwitch")
        BurstStages.begin("TabActivated")
        defer { BurstStages.end() }
        commandMode = nil
        if let split, !split.contains(tab.id) { self.split = nil }
        if let space = tab.spaceID ?? space, space != spaceID { switchSpace(to: space, restoringTab: false) }
        if !isPrivate(tab) { model.markActive(tab) }
        let previous = activeTabID
        activeTabID = tab.id
        if let spaceID { lastTabPerSpace[spaceID] = tab.id }
        #if !BOAZ_CHROMIUM
        if previous != tab.id { Extensions.shared.didActivate(tab, previous: previous, in: self) }
        #endif
    }

    /// A new Today tab, at the top or right below `source`.
    /// One opened in the background starts loading without taking the window.
    func openTab(_ url: URL, title: String? = nil, below source: SidebarItem? = nil, inBackground: Bool = false,
                 engine: BrowserEngineKind? = nil) {
        PerformanceSignposts.untilDrawn("NewTab")
        let tab: SidebarItem
        if isIncognito {
            let slot = incognitoSlot(below: source)
            tab = SidebarItem(id: UUID().uuidString, spaceID: nil, profileID: "incognito", parentID: nil,
                              kind: .tab, title: title ?? url.host(), url: url, position: slot.position, lastActiveAt: .now)
            withMotion(.standard) { incognitoTabs.insert(tab, at: slot.index) }
        } else {
            // Site rules never apply here: a tab the user opens stays in this space. Only a link from another app is routed (`openExternal`).
            guard let new = withMotion(.standard, {
                model.newTab(url, title: title, in: spaceID, below: source)
            }) else { return }
            tab = new
        }
        #if BOAZ_CHROMIUM
        if let engine, createChromiumPage != nil {
            engineChoices[tab.id] = engine
            if !isIncognito {
                do { try model.store?.setTabEngine(engine == .chromium ? .chromium : .webkit,
                                                   tabID: tab.id, profileID: tab.profileID) }
                catch { model.showToast("The browser engine choice could not be saved.") }
            }
        }
        #endif
        if inBackground {
            do { _ = try enginePage(for: tab) }
            catch { model.showToast(error.localizedDescription) }
        } else { activate(tab) }
    }

    /// Where a new private tab goes: right below `source` when it's one, otherwise at the top.
    private func incognitoSlot(below source: SidebarItem?) -> (index: Int, position: Double) {
        let index = source.flatMap { source in incognitoTabs.firstIndex { $0.id == source.id } }.map { $0 + 1 } ?? 0
        let above = index > 0 ? incognitoTabs[index - 1].position : nil
        let below = index < incognitoTabs.count ? incognitoTabs[index].position : nil
        let position = switch (above, below) {
        case let (above?, below?): (above + below) / 2
        case let (above?, nil): above + 1
        default: (below ?? 1) - 1
        }
        return (index, position)
    }

    func load(_ url: URL) {
        guard let tab = activeTab else { openTab(url); return }
        do { try enginePage(for: tab).navigate(to: url) }
        catch { model.showToast(error.localizedDescription) }
    }

    func didNavigate(_ tabID: String, url: URL?, title: String) {
        if let engine = enginePages[tabID], engine.kind == .chromium,
           engine.state.lifecycle == .active, !engine.state.isLoading, engine.state.loadFailure == nil,
           let url, url.absoluteString != "about:blank", engine.state.url == url,
           chromiumPinnedLandings[tabID]?.pageID != engine.id {
            chromiumPinnedLandings[tabID] = (engine.id, url)
        }
        if let index = incognitoTabs.firstIndex(where: { $0.id == tabID }) {
            if let url, url.absoluteString != "about:blank" { incognitoTabs[index].url = url }
            if !title.isEmpty { incognitoTabs[index].title = title }
            return
        }
        model.didNavigate(tabID, url: url, title: title)
    }

    /// A tab's page committed a new load, which its history visit is recorded for. Private tabs leave none.
    func didCommitLoad(_ tabID: String) {
        guard !incognitoTabs.contains(where: { $0.id == tabID }), let page = pages[tabID] else { return }
        model.didCommitLoad(tabID, url: page.url)
    }

    /// Pages that animate their title (unread counts, timers) would otherwise save, sync and refetch the whole
    /// sidebar on every tick. A title change is saved at once, then at most every two seconds with the latest title.
    /// A new page gets its title saved at once, not after the previous page's cooldown.
    /// While a load is in flight the page reports the address it's trying, which may never load: that address is
    /// saved once the load commits (`committed`), so a failed load leaves no visit under the previous page's title.
    func didChangeURL(_ tabID: String, committed: Bool = false) {
        guard let page = pages[tabID], committed || !page.isLoading else { return }
        titleCooldowns[tabID] = nil
        savedURLs[tabID] = page.url
        if !committed, !incognitoTabs.contains(where: { $0.id == tabID }) {
            model.didChangeAddress(tabID, url: page.url, title: page.title)
        }
        didNavigate(tabID, url: page.url, title: page.title)
    }

    func didChangeTitle(_ tabID: String) {
        guard titleCooldowns[tabID] == nil else { titleCooldowns[tabID] = true; return }
        // The old page's title ticking while another address loads isn't that address's title.
        guard let page = pages[tabID], !page.isLoading || page.url == savedURLs[tabID] else { return }
        didNavigate(tabID, url: page.url, title: page.title)
        // A single-page app's new route: its colors may have changed with it.
        followWebKitSiteEdges(tabID, page: page, newLoad: false)
        titleCooldowns[tabID] = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.titleCooldowns.removeValue(forKey: tabID) == true { self?.didChangeTitle(tabID) }
        }
    }

    /// Puts a page loaded again back where it was, and learns its favicon (skipped for incognito) once it finishes
    /// loading.
    func pageDidFinishLoading(page: WebPage) {
        guard !page.isLoading else { return }
        let id = pages.first(where: { $0.value === page })?.key
        if let id, let state = pendingRestores.removeValue(forKey: id), page.url?.isSamePage(as: state.url) == true {
            Task { await state.restore(on: page) }
        }
        if let id { followWebKitSiteEdges(id, page: page, newLoad: true) }
        guard !isIncognito, let pageURL = page.url else { return }
        Task {
            guard let href = try? await page.callJavaScript(Favicons.discoveryScript, contentWorld: .defaultClient) as? String,
                  let iconURL = URL(string: href, relativeTo: pageURL)?.absoluteURL else { return }
            Favicons.shared.learn(iconURL: iconURL, forPageAt: pageURL, isPrivate: false)
        }
    }

    /// The page's process ended: the reload that follows goes back to where the page was. The page has no address
    /// until then; the tab's is the one it showed.
    func pageDidTerminate(_ tabID: String) {
        guard let state = pageStates[tabID], let url = pages[tabID]?.url ?? tab(tabID)?.url,
              url.isSamePage(as: state.url) else { return }
        pendingRestores[tabID] = state
    }

    /// Where the page's scrolling came to rest (the page's script reports it). Not while the page waits to be put
    /// back (until then it sits at the top), nor once it has left view: off screen it is laid out at another size,
    /// which moves a page scrolled to its end. One that finished loading while no pane watched it isn't put back.
    private func pageDidSettle(_ state: PageState, tabID: String) {
        if pendingRestores[tabID] != nil {
            guard pages[tabID]?.isLoading == false else { return }
            pendingRestores[tabID] = nil
        }
        guard pagesInView.contains(tabID), tab(tabID) != nil else { return }
        pageStates.set(state, for: tabID)
    }

    /// Reads and keeps where a page in view is, as Boaz goes to the background. A page only scrolls in view, so its last
    /// report there already says where it is.
    private func rememberPageState(_ tabID: String) async {
        #if BOAZ_CHROMIUM
        if cachedChromiumPage(for: tabID) != nil {
            await rememberChromiumPageState(tabID)
            return
        }
        #endif
        guard pendingRestores[tabID] == nil, pagesInView.contains(tabID), let page = pages[tabID], !page.isLoading,
              let state = await PageState.read(page), pendingRestores[tabID] == nil, tab(tabID) != nil else { return }
        pageStates.set(state, for: tabID)
    }

    /// Boaz is going to the background.
    func rememberPagesInView() {
        for id in pagesInView { Task { await rememberPageState(id) } }
    }

    /// ⌘W: archives a Today tab; a pinned or favorite tab just unloads (it stays in the sidebar). With the command
    /// bar open, it only closes the bar; with several tabs picked in the sidebar, it closes them all.
    func closeActive() {
        if commandMode != nil { commandMode = nil; return }
        if sidebarVisible || sidebarPeeking, !selectedTabs.isEmpty { closeSelectedTabs(); return }
        guard let tab = activeTab else { window?.performClose(nil); return }
        close(tab)
    }

    func close(_ tab: SidebarItem) {
        #if BOAZ_CHROMIUM
        if let engine = enginePages[tab.id], engine.kind == .chromium {
            if pendingChromiumCloses[tab.id] == nil { pendingChromiumCloses[tab.id] = tab }
            requestChromiumClose(tab.id, engine: engine)
            return
        }
        #endif
        finishClose(tab)
    }

    /// Closes `tabs`, with one Undo for all it archives. The window moves first to a tab that stays, so it doesn't open
    /// each of the others on the way.
    func closeTogether(_ tabs: [SidebarItem]) {
        let ids = Set(tabs.map(\.id))
        let open = activeTab
        if let split, ids.contains(split.leading) || ids.contains(split.trailing) {
            self.split = nil
            if let stays = [split.leading, split.trailing].first(where: { !ids.contains($0) }) { activeTabID = stays }
        }
        if let open, activeTabID == open.id, ids.contains(open.id) { activeTabID = neighbor(of: open, besides: ids)?.id }
        let batch = UUID()
        for tab in tabs {
            closeBatches[tab.id] = batch
            close(tab)
        }
    }

    /// Archives every other Today tab in this tab's list; pinned tabs and favorites are untouched.
    func closeOthers(_ tab: SidebarItem) {
        for other in todayTabs(around: tab) where other.id != tab.id { close(other) }
    }

    /// Archives the Today tabs below this one in its list.
    func closeBelow(_ tab: SidebarItem) {
        let tabs = todayTabs(around: tab)
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        for other in tabs[(index + 1)...] { close(other) }
    }

    /// The Today list `tab` sits in: this window's incognito tabs, or its space's Today tabs.
    private func todayTabs(around tab: SidebarItem) -> [SidebarItem] {
        if isPrivate(tab) { return incognitoTabs }
        guard let space = model.space(tab.spaceID) ?? currentSpace else { return [] }
        return model.todayTabs(in: space)
    }

    private func finishClose(_ tab: SidebarItem) {
        #if BOAZ_CHROMIUM
        chromiumPreviews[tab.id] = nil
        if isPrivate(tab) || !model.isPinned(tab) || pendingRemovals.contains(tab.id) {
            // Archived: its saved look goes too. An unloaded pinned tab keeps it for its return.
            TabSnapshots.remove(tabID: tab.id, profileID: tab.profileID)
            engineChoices[tab.id] = nil
            engineRoutingFailures.remove(tab.id)
            if !isPrivate(tab) {
                do { try model.store?.setTabEngine(nil, tabID: tab.id, profileID: tab.profileID) }
                catch { model.showToast("The closed tab's engine choice could not be removed.") }
            }
        }
        #endif
        let batch = closeBatches.removeValue(forKey: tab.id)
        let next = neighbor(of: tab)
        if let split, split.contains(tab.id) {
            self.split = nil
            activeTabID = split.leading == tab.id ? split.trailing : split.leading
        } else if activeTabID == tab.id {
            activeTabID = next?.id
        }
        finishUnload(tab.id)
        // A closed tab opens fresh, a pinned one at its pinned page's top.
        pageStates.remove(tab.id)
        withMotion(.standard) {
            if isPrivate(tab) {
                incognitoTabs.removeAll { $0.id == tab.id }
            } else if pendingRemovals.remove(tab.id) != nil {
                // Where it is now: it may have moved while its page was closing.
                model.archive(model.item(tab.id) ?? tab)
            } else if !model.isPinned(tab) {
                model.archive(tab, batch: batch)
            }
        }
    }

    #if BOAZ_CHROMIUM
    private func rememberChromiumPageState(_ id: String) async {
        guard let page = cachedChromiumPage(for: id),
              chromiumScrollTasks[id] == nil,
              let state = await ChromiumPageServices.captureScroll(from: page),
              cachedChromiumPage(for: id) === page, tab(id) != nil else { return }
        pageStates.set(state, for: id)
    }

    /// Every tab, shown or loading in the background, takes its page's address and title, and learns its favicon.
    private func followChromiumPage(_ id: String, page: ChromiumEnginePageAdapter) {
        let state = page.state
        // An error page has no colors of its own: the open tab goes back to the page card's.
        if state.loadFailure != nil, !state.isLoading { clearSiteEdges(id) }
        guard state.lifecycle == .active, !state.isLoading, state.loadFailure == nil else { return }
        followSiteEdges(id, document: "\(page.handle):\(state.navigationID):\(state.url?.absoluteString ?? "")",
                        title: state.title, url: state.url, isPrivate: page.profile.isPrivate,
                        painted: !state.awaitingPaint)
        // Recorded first, so the title below names the new visit. Incognito pages leave none.
        if !page.profile.isPrivate {
            recordChromiumVisit(id, page: page)
            PageMemoryCapture.shared.pageSettled(tabID: id, page: page, in: self)
        }
        didNavigate(id, url: state.url, title: state.title)
        guard !page.profile.isPrivate, let url = state.url else { return }
        let document = "\(state.navigationID):\(url.absoluteString)"
        guard chromiumFaviconDocuments[id] != document else { return }
        chromiumFaviconDocuments[id] = document
        Task { await ChromiumPageServices.learnFavicon(from: page) }
    }

    /// History as WebKit tabs keep it (`didCommitLoad`, `didChangeURL`): one visit for each new document a page
    /// settles on, and one for each address a settled document moves to on its own (`pushState`). Chromium's state
    /// is followed only once a load settles, so a load that fails or is left before it finishes adds none.
    private func recordChromiumVisit(_ id: String, page: ChromiumEnginePageAdapter) {
        let document = "\(page.handle):\(page.state.navigationID)"
        if chromiumVisitDocuments[id] != document {
            chromiumVisitDocuments[id] = document
            model.didCommitLoad(id, url: page.state.url)
        } else {
            model.didChangeAddress(id, url: page.state.url, title: page.state.title)
        }
    }

    private func prepareChromiumScroll(_ id: String, page: ChromiumEnginePageAdapter) {
        guard page.state.lifecycle == .active, !page.state.isLoading,
              page.state.loadFailure == nil,
              chromiumScrollDocuments[id] != page.state.navigationID else { return }
        chromiumScrollTasks[id]?.cancel()
        let navigation = page.state.navigationID
        chromiumScrollDocuments[id] = navigation
        let saved = pendingRestores[id]
        chromiumScrollTasks[id] = Task { [weak self, weak page] in
            guard let self, let page else { return }
            do {
                try await ChromiumPageServices.prepareScroll(on: page, restoring: saved)
                guard !Task.isCancelled, cachedChromiumPage(for: id) === page,
                      page.state.navigationID == navigation else { return }
                pendingRestores[id] = nil
            } catch {
                guard !Task.isCancelled, chromiumScrollDocuments[id] == navigation else { return }
                chromiumScrollDocuments[id] = nil
            }
            chromiumScrollTasks[id] = nil
        }
    }

    /// `archive` false closes without saving the page (`saveChromiumArchive`); its last-look image stays.
    @discardableResult
    private func requestChromiumClose(_ tabID: String, engine: EnginePage, automatic: Bool = false,
                                      archive: Bool = true) -> Task<Void, Never>? {
        guard !pendingChromiumUnloads.contains(tabID) else { return nil }
        pendingChromiumUnloads.insert(tabID)
        if frozenChromiumPages.remove(tabID) != nil {
            try? (engine.adapter as? ChromiumEnginePageAdapter)?.setFrozen(false)
        }
        return Task {
            await rememberChromiumPageState(tabID)
            guard enginePages[tabID] === engine else { return }
            // A close the user asked for while this one waited (`close`) goes ahead even if the page is in view.
            if automatic, pendingChromiumCloses[tabID] == nil {
                guard !pagesInView.contains(tabID),
                      let page = engine.adapter as? ChromiumEnginePageAdapter,
                      !page.isBusyForResidency else {
                    pendingChromiumUnloads.remove(tabID)
                    return
                }
            }
            if archive { await saveChromiumArchive(tabID, engine: engine) }
            guard enginePages[tabID] === engine else { return }
            // Saving takes a moment; a page shown again meanwhile stays.
            if automatic, pendingChromiumCloses[tabID] == nil, pagesInView.contains(tabID) {
                pendingChromiumUnloads.remove(tabID)
                return
            }
            do {
                try engine.close()
            } catch {
                pendingChromiumUnloads.remove(tabID)
                pendingChromiumCloses[tabID] = nil
                closeBatches[tabID] = nil
                pendingRemovals.remove(tabID)
                protectedTransitions[tabID] = nil
                pendingEngineSwitches.removeValue(forKey: tabID)
                reservedWebKitTabs.remove(tabID)
                _ = reportExternalTabs()
                model.showToast("Could not close page: \(error.localizedDescription)")
            }
        }
    }

    /// A page that has to close while its tab stays leaves itself behind as MHTML, marked where it was scrolled, so
    /// its tab comes back to it at once (`showChromiumSnapshot`). Never for Incognito or a page that didn't load.
    private func saveChromiumArchive(_ tabID: String, engine: EnginePage) async {
        guard pendingEngineSwitches[tabID] == nil, let tab = tab(tabID), !isPrivate(tab),
              pendingChromiumCloses[tabID] == nil || model.isPinned(tab) && !pendingRemovals.contains(tabID),
              let page = engine.adapter as? ChromiumEnginePageAdapter, page.state.lifecycle == .active,
              !page.state.isLoading, page.state.loadFailure == nil, let url = page.state.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let file = await TabSnapshots.archiveFile(tabID: tabID, profileID: tab.profileID) else { return }
        // Where it was scrolled, as an element the saved page's address can point at: scripts don't run there.
        _ = try? await page.executeTrusted(function: """
            () => {
                document.getElementById('boaz-last-look')?.remove();
                const mark = document.createElement('div');
                mark.id = 'boaz-last-look';
                mark.style.cssText = `position:absolute;top:${scrollY}px;left:${scrollX}px;width:1px;height:1px;` +
                    'visibility:hidden;pointer-events:none';
                document.documentElement.appendChild(mark);
                return null;
            }
            """, arguments: [:])
        let size = (try? await page.saveMHTML(to: file)) ?? 0
        TabSnapshots.archived(tabID: tabID, url: page.state.url == url ? url : nil, size: size, profileID: tab.profileID)
    }

    /// A tab whose page had to close shows its saved page while the live one reloads underneath: sharp, where it was
    /// scrolled, and readable at once (scroll, select, copy). It's read-only: the saved page's scripts and network are
    /// off, and a link clicked there opens in the live page (`chromiumPageEvent`).
    func showChromiumSnapshot(for tab: SidebarItem, live: ChromiumEnginePageAdapter) async {
        // Once, on the first load of a page just created for the tab: never over a reload later.
        guard chromiumSnapshotPages[tab.id]?.page == live.handle else { return }
        chromiumSnapshotPages[tab.id] = nil
        guard chromiumSnapshots[tab.id] == nil, !isPrivate(tab), live.state.isLoading,
              let url = live.state.url ?? tab.url, let factory = createChromiumSnapshotPage else {
            TabSnapshots.dropArchive(tabID: tab.id, profileID: tab.profileID)
            return
        }
        guard let file = await TabSnapshots.claimArchive(tabID: tab.id, url: url, profileID: tab.profileID) else { return }
        // Reading it takes a moment: the tab may have been left, or its page loaded or closed, meanwhile.
        guard !Task.isCancelled, pagesInView.contains(tab.id), cachedChromiumPage(for: tab.id) === live,
              live.state.isLoading, chromiumSnapshots[tab.id] == nil,
              var address = URLComponents(url: file, resolvingAgainstBaseURL: false) else {
            TabSnapshots.dropClaimed(file)
            return
        }
        address.fragment = "boaz-last-look"
        guard let address = address.url, let snapshot = try? factory(tab, address).adapter as? ChromiumEnginePageAdapter
        else {
            TabSnapshots.dropClaimed(file)
            return
        }
        chromiumSnapshots[tab.id] = ChromiumSnapshot(page: snapshot, url: url, file: file)
        // Chromium makes a new page its active one; the window's active tab's page stays it.
        if !applyingChromiumActivation, let active = activeTabID, let engine = enginePages[active] {
            activateChromiumPage?(engine)
        }
        // A load that never finishes doesn't keep the saved page up.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, chromiumSnapshots[tab.id]?.page === snapshot else { return }
            closeChromiumSnapshot(tab.id)
        }
    }

    /// The live page is ready: it takes over where the user has scrolled the saved page to, then the saved page fades
    /// out and closes (an instant swap with Reduce Motion).
    func handOverChromiumSnapshot(_ tabID: String, to live: ChromiumEnginePageAdapter) async {
        guard let entry = chromiumSnapshots[tabID] else { return }
        let (snapshot, url) = (entry.page, entry.url)
        // The live page's own return to its place (`prepareChromiumScroll`) goes first.
        for _ in 0..<20 where chromiumScrollTasks[tabID] != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if var place = pageStates[tabID]?.place, place.url == url, live.state.url == url,
           let point = try? await snapshot.scrollPosition(), chromiumSnapshots[tabID]?.page === snapshot,
           cachedChromiumPage(for: tabID) === live, live.state.url == url,
           abs(point.x - place.window.left) > 2 || abs(point.y - place.window.top) > 2 {
            place.window = .init(path: nil, top: point.y, left: point.x, atBottom: false)
            try? await PageState(place: place, savedAt: .now).beginRestore(on: live)
        }
        closeChromiumSnapshot(tabID)
    }

    /// The saved page fades out and closes (instant with Reduce Motion), and its file goes (the one taken for this
    /// showing, never a newer save).
    func closeChromiumSnapshot(_ tabID: String) {
        guard let entry = chromiumSnapshots[tabID] else { return }
        let instant = Motion.reduceMotion
        if instant {
            chromiumSnapshots[tabID] = nil
        } else {
            withMotion(.standard) { chromiumSnapshots[tabID] = nil }
        }
        Task {
            if !instant { try? await Task.sleep(for: .milliseconds(400)) }
            try? entry.page.close()
            TabSnapshots.dropClaimed(entry.file)
        }
    }

    /// Whether this window shows the Chromium page, as a tab or its peek.
    func showsChromiumPage(_ handle: BoazHostPage) -> Bool {
        (peek?.nativePage?.adapter as? ChromiumEnginePageAdapter)?.handle == handle
            || enginePages.values.contains { ($0.adapter as? ChromiumEnginePageAdapter)?.handle == handle }
            || chromiumSnapshots.values.contains { $0.page.handle == handle }
    }

    /// The page's context menu chose Open Link in Split View. A peek closes first, so the link opens beside its tab.
    func openLinkInSplit(_ url: URL, from handle: BoazHostPage) {
        if (peek?.nativePage?.adapter as? ChromiumEnginePageAdapter)?.handle == handle { closePeek() }
        openInSplit(url)
    }

    /// The page's context menu chose Explain (with a selection) or Ask About This Page.
    func askAboutPage(_ handle: BoazHostPage, selection: String) {
        guard let entry = enginePages.first(where: { ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == handle }),
              let tab = tab(entry.key) else { return }
        ai = selection.isEmpty ? .page(tabID: tab.id, mode: .ask) : .explain(tabID: tab.id, selection: selection)
    }

    /// The page's context menu chose Summarize Page.
    func summarizePage(_ handle: BoazHostPage) {
        guard let entry = enginePages.first(where: { ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == handle }),
              let tab = tab(entry.key) else { return }
        ai = .page(tabID: tab.id, mode: .summary)
    }

    func chromiumPageEvent(_ handle: BoazHostPage, event: BoazHostPageEvent) {
        if let tabID = chromiumSnapshots.first(where: { $0.value.page.handle == handle })?.key,
           let snapshot = chromiumSnapshots[tabID] {
            // A link clicked in a saved page opens in the live one.
            if event == BOAZ_HOST_PAGE_CLOSED {
                chromiumSnapshots[tabID] = nil
                TabSnapshots.dropClaimed(snapshot.file)
            } else if event == BOAZ_HOST_PAGE_RENDERER_FAILED {
                closeChromiumSnapshot(tabID)
            } else if let url = snapshot.page.state.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                closeChromiumSnapshot(tabID)
                try? cachedChromiumPage(for: tabID)?.navigate(to: url)
            }
            return
        }
        if let native = peek?.nativePage,
           (native.adapter as? ChromiumEnginePageAdapter)?.handle == handle {
            if event == BOAZ_HOST_PAGE_CLOSED {
                peek = nil
                chromiumPeekClosing = false
                chromiumLayoutChanged?()
                if let next = queuedChromiumPeek {
                    queuedChromiumPeek = nil
                    openPeek(next.url, profileID: next.profileID)
                }
            } else if event == BOAZ_HOST_PAGE_CLOSE_CANCELLED {
                chromiumPeekClosing = false
                queuedChromiumPeek = nil
            }
            return
        }
        guard let entry = enginePages.first(where: {
            ($0.value.adapter as? ChromiumEnginePageAdapter)?.handle == handle
        }) else { return }
        let id = entry.key
        if let page = entry.value.adapter as? ChromiumEnginePageAdapter {
            // A first load that ended without its saved page showing leaves it unshown for good.
            if let first = chromiumSnapshotPages[id], first.page == page.handle {
                if page.state.isLoading {
                    chromiumSnapshotPages[id]?.loading = true
                } else if first.loading || page.state.loadFailure != nil || page.state.lifecycle == .crashed {
                    chromiumSnapshotPages[id] = nil
                    TabSnapshots.dropArchive(tabID: id, profileID: tab(id)?.profileID)
                }
            }
            // A live page that fails or crashes shows that, not the saved page over it.
            if page.state.loadFailure != nil || page.state.lifecycle == .crashed { closeChromiumSnapshot(id) }
            if page.state.lifecycle == .crashed {
                pendingRestores[id] = pageStates[id]
                chromiumScrollTasks.removeValue(forKey: id)?.cancel()
                chromiumScrollDocuments[id] = nil
                // The crash page has no colors of its own: the open tab goes back to the page card's.
                clearSiteEdges(id)
            } else {
                prepareChromiumScroll(id, page: page)
                followChromiumPage(id, page: page)
                SiteStyles.shared.pageChanged(page)
            }
        }
        if event == BOAZ_HOST_PAGE_CLOSE_CANCELLED {
            pendingChromiumUnloads.remove(id)
            pendingChromiumCloses[id] = nil
            closeBatches[id] = nil
            pendingRemovals.remove(id)
            protectedTransitions[id] = nil
            pendingEngineSwitches.removeValue(forKey: id)
            reservedWebKitTabs.remove(id)
            _ = reportExternalTabs()
            if let tab = model.undoReopen(id) { activate(tab) }
        } else if event == BOAZ_HOST_PAGE_CLOSED {
            let closingTab = pendingChromiumCloses.removeValue(forKey: id)
            pendingChromiumUnloads.remove(id)
            // Another window may still ask "Leave site?" for its own page of the tab.
            if !model.openBrowsers.contains(where: { $0 !== self && $0.enginePages[id] != nil }) { model.reopenedTabClosed(id) }
            if pendingRemovals.contains(id), let tab = closingTab ?? tab(id) {
                // Removed while a protected-video switch was closing it: archived, not reopened in WebKit.
                pendingEngineSwitches.removeValue(forKey: id)
                reservedWebKitTabs.remove(id)
                finishClose(tab)
                _ = reportExternalTabs()
            } else if let destination = pendingEngineSwitches[id] {
                // Keep the reservation until the replacement page has been created.
                finishUnload(id)
                commitEngineSwitch(id, to: .webKit, url: destination)
                pendingEngineSwitches.removeValue(forKey: id)
                _ = reportExternalTabs()
            } else if let closingTab { finishClose(closingTab) } else { finishUnload(id) }
        }
    }
    #endif

    /// A middle-click on a sidebar tab closes it as its row's button does, except that a pinned tab with nothing
    /// loaded leaves Pinned for the Archive, after a warning the user can turn off.
    func middleClick(_ tab: SidebarItem) {
        guard model.isPinned(tab), pages[tab.id] == nil else { close(tab); return }
        if Preferences.skipsPinnedRemovalWarning { removePinned(tab) } else { pinnedTabToRemove = tab }
    }

    /// A middle click anywhere but a sidebar tab: where it leads opens in a new tab right below the open one, in the
    /// background, as a middle-clicked link does.
    func openInNewTab(_ url: URL, title: String? = nil, below source: SidebarItem? = nil) {
        openTab(url, title: title.flatMap { $0.isEmpty ? nil : $0 }, below: source ?? activeTab, inBackground: true)
    }

    #if BOAZ_CHROMIUM
    /// The page `offset` steps back (negative) or forward in `adapter`'s history, in a new background tab.
    func openHistoryEntryInNewTab(_ adapter: ChromiumEnginePageAdapter, offset: Int32) {
        do {
            guard let entry = try adapter.historySnapshot().first(where: { $0.offset == offset }),
                  let url = URL(string: entry.url) else { return }
            openInNewTab(url, title: entry.title)
        } catch { model.showToast("Could not read page history: \(error.localizedDescription)") }
    }
    #endif

    func removePinned(_ tab: SidebarItem) {
        #if BOAZ_CHROMIUM
        chromiumPreviews[tab.id] = nil
        TabSnapshots.remove(tabID: tab.id, profileID: tab.profileID)
        #endif
        withMotion(.standard) { model.archive(tab) }
    }

    func reopenClosedTab() {
        guard !isIncognito, let tab = withMotion(.standard, {
            model.reopenClosedTab()
        }) else { return }
        activate(tab)
    }

    func togglePinActive() {
        guard let tab = activeTab, !isPrivate(tab) else { return }
        withMotion(.standard) { togglePin(tab) }
    }

    func copyActiveURL() {
        guard let url = activeURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        model.showToast("Copied URL")
    }

    func stopLoading() {
        navigateEngine { try $0.stopLoading() }
    }

    func reload() {
        if let id = activeTabID, let engine = enginePages[id], engine.kind == .chromium {
            navigateEngine { try $0.reload() }
            return
        }
        activePage?.reload(tabURL: activeTabID.flatMap { loadFailures[$0]?.url } ?? activeTab?.url)
    }

    /// ⌘⇧R: forgets the site's cookies and stored data in the tab's profile, then reloads from the server. Only that
    /// site goes: WebKit keeps website data by registrable domain, so `www.example.com` clears `example.com`'s.
    func hardReload() {
        #if BOAZ_CHROMIUM
        // As in Chrome: Chromium tabs reload bypassing the cache and keep cookies.
        if let engine = activeEnginePage, engine.kind == .chromium {
            navigateEngine { page in
                guard let adapter = page.adapter as? ChromiumEnginePageAdapter else { throw EnginePageError.unavailable }
                try adapter.reloadFromOrigin()
            }
            return
        }
        #endif
        guard let tab = activeTab, let page = activePage else { return }
        let tabURL = loadFailures[tab.id]?.url ?? tab.url
        let host = activeURL?.host()?.lowercased()
        let store = dataStore(profileID: tab.profileID)
        Task {
            if let host {
                let types = WKWebsiteDataStore.allWebsiteDataTypes()
                let site = await store.dataRecords(ofTypes: types).filter {
                    let domain = $0.displayName.lowercased()
                    return host == domain || host.hasSuffix("." + domain)
                }
                if !site.isEmpty { await store.removeData(ofTypes: types, for: site) }
            }
            page.reload(tabURL: tabURL, fromOrigin: true)
        }
    }

    func goBack() {
        navigateEngine { try $0.goBack() }
    }

    func goForward() {
        navigateEngine { try $0.goForward() }
    }

    func zoom(_ change: PageZoom.Change) {
        if let id = activeTabID, let engine = enginePages[id], engine.kind == .chromium {
            let action: EngineZoomChange = switch change {
            case .in: .increase
            case .out: .decrease
            case .reset: .reset
            }
            navigateEngine { showZoom(try $0.changeZoom(action)) }
            return
        }
        guard let page = activePage else { return }
        PageZoom.change(change, for: page, isPrivate: isIncognito)
        showZoom(PageZoom.level(for: page.url, isPrivate: isIncognito))
    }

    /// Shows the zoom tag at the window's top right for a moment after each zoom change.
    private func showZoom(_ level: Double) {
        zoomTag = level
        zoomTagTimer?.cancel()
        zoomTagTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.zoomTag = nil }
        }
    }

    /// Prints the active page through a PDF of it, split across sheets at the paper's width.
    func printActive() {
        guard let page = activePage else { return }
        Task {
            guard let data = try? await page.exported(as: .pdf()), let image = NSImage(data: data) else {
                model.showToast("Couldn't print this page")
                return
            }
            let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
            view.image = image
            view.imageScaling = .scaleProportionallyUpOrDown
            let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            let operation = NSPrintOperation(view: view, printInfo: info)
            operation.jobTitle = page.title.isEmpty ? (page.url?.host() ?? "Boaz") : page.title
            if let window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { operation.run() }
        }
    }

    func cycleTab(by offset: Int) {
        let tabs = cycleTabs
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex { $0.id == activeTabID } ?? (offset > 0 ? -1 : 0)
        activate(tabs[(index + offset + tabs.count) % tabs.count])
    }

    func selectFavorite(_ number: Int) {
        let favorites = model.favorites(profileID: currentSpace?.profileID)
        guard favorites.indices.contains(number - 1) else { return }
        activate(favorites[number - 1])
    }

    /// The tab to show once `tab` closes: the next in its list, else the one before, passing over `closing`.
    private func neighbor(of tab: SidebarItem, besides closing: Set<String> = []) -> SidebarItem? {
        let siblings = isPrivate(tab) ? incognitoTabs
            : model.sidebar.children(of: tab.parentID ?? "").filter {
                // Another device's Today tabs aren't in this Mac's sidebar.
                $0.kind == .tab && ($0.deviceID == nil || $0.deviceID == model.deviceID)
            }
        guard let index = siblings.firstIndex(where: { $0.id == tab.id }) else { return nil }
        return siblings[(index + 1)...].first { !closing.contains($0.id) }
            ?? siblings[..<index].last { !closing.contains($0.id) }
    }

    // MARK: Spaces

    func switchSpace(to id: String, restoringTab: Bool = true) {
        #if BOAZ_CHROMIUM
        awaitedChromiumProfile = nil
        #endif
        guard id != spaceID, !isIncognito else { return }
        #if BOAZ_CHROMIUM
        if let space = model.space(id), awaitsChromiumProfile(space.profileID, { [weak self] in
            self?.switchSpace(to: id, restoringTab: restoringTab)
        }) { return }
        #endif
        let spaces = model.sidebar.spaces
        let from = spaces.firstIndex { $0.id == spaceID } ?? 0
        let to = spaces.firstIndex { $0.id == id } ?? 0
        if let spaceID, let activeTabID { lastTabPerSpace[spaceID] = activeTabID }
        withMotion(.emphasized) {
            spaceEdge = to >= from ? .trailing : .leading
            currentSpaceID = id
            guard restoringTab else { return }
            split = nil
            activeTabID = tabToShow(in: id)?.id
        }
    }

    /// The tab a switch to space `id` shows: a favorite already open that the space shares (same profile) stays;
    /// otherwise the tab last used there, else its most recently used one. Nil shows the empty New Tab page.
    private func tabToShow(in id: String) -> SidebarItem? {
        guard let space = model.space(id) else { return nil }
        let belongs = { (tab: SidebarItem) in
            tab.spaceID == id || (self.model.isFavorite(tab) && tab.profileID == space.profileID)
        }
        if let active = activeTab, model.isFavorite(active), belongs(active) { return active }
        if let remembered = lastTabPerSpace[id].flatMap(tab), belongs(remembered) { return remembered }
        return model.visibleTabs(in: space).filter { $0.spaceID == id }
            .max { ($0.lastActiveAt ?? .distantPast) < ($1.lastActiveAt ?? .distantPast) }
    }

    func shiftSpace(by offset: Int) {
        let spaces = model.sidebar.spaces
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }),
              spaces.indices.contains(index + offset) else { return }
        switchSpace(to: spaces[index + offset].id)
    }

    func selectSpace(_ number: Int) {
        let spaces = model.sidebar.spaces
        guard spaces.indices.contains(number - 1) else { return }
        switchSpace(to: spaces[number - 1].id)
    }

    /// Opens the space editor to name, icon and color the new space before it's created.
    func newSpace() { spaceEditor = SpaceEditorRequest(spaceID: nil) }

    // MARK: Command bar

    /// Keys typed right after ⌘T or ⌘L can arrive before the field has the keyboard, and would reach the page.
    /// Until the bar takes them (`endTypeAhead`), plain typing is held here.
    private func beginTypeAhead() {
        commandSession = UUID()
        endTypeAhead()
        typeAheadMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let held = MainActor.assumeIsolated { self?.holdTypeAhead(event) ?? false }
            return held ? nil : event
        }
    }

    private func holdTypeAhead(_ event: NSEvent) -> Bool {
        // An input method (Japanese, Chinese, Korean) composes the keys itself, so they aren't held.
        guard event.window === window, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              !Self.usesInputMethod else { return false }
        // Nothing typed after Return belongs to what it submits; held, so it doesn't reach the page either.
        if typeAheadSubmits { return true }
        switch event.keyCode {
        case 51: // Delete
            if typeAhead.isEmpty { typeAheadClears = true } else { typeAhead.removeLast() }
            return true
        case 36, 76: // Return, Enter
            typeAheadSubmits = true
            return true
        default:
            // Printable text only: Escape, Tab and the arrow and function keys keep their meaning.
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
            }) else { return false }
            typeAhead += text
            return true
        }
    }

    private static var usesInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() != kTISTypeKeyboardLayout
    }

    /// Stops holding keys and returns what was typed meanwhile, whether Delete was pressed with nothing typed, and
    /// whether Return followed.
    @discardableResult
    func endTypeAhead() -> (text: String, clear: Bool, submit: Bool) {
        if let typeAheadMonitor { NSEvent.removeMonitor(typeAheadMonitor) }
        typeAheadMonitor = nil
        defer { typeAhead = ""; typeAheadClears = false; typeAheadSubmits = false }
        return (typeAhead, typeAheadClears, typeAheadSubmits)
    }

    // MARK: Split view & peek

    func toggleSplit() {
        if split != nil {
            withMotion(.standard) { split = nil }
        } else if activeTab != nil {
            commandMode = .split
        }
    }

    func openInSplit(_ tab: SidebarItem) {
        commandMode = nil
        guard let active = activeTab, active.id != tab.id else { activate(tab); return }
        if !isPrivate(tab) { model.markActive(tab) }
        withMotion(.standard) {
            split = Split(leading: active.id, trailing: tab.id)
            activeTabID = tab.id
        }
    }

    func openInSplit(_ url: URL) {
        guard let active = activeTab else { openTab(url); return }
        openTab(url)
        guard let new = activeTab, new.id != active.id else { return }
        withMotion(.standard) {
            split = Split(leading: active.id, trailing: new.id)
        }
    }

    func focusPane(_ id: String) {
        guard activeTabID != id else { return }
        activeTabID = id
    }

    func openPeek(_ url: URL, profileID: String?) {
        let profileID = profileID ?? currentSpace?.profileID
        #if BOAZ_CHROMIUM
        if createChromiumPage != nil {
            chromiumPeekTask?.cancel()
            guard let factory = createChromiumPeekPage, let identity = chromiumProfileIdentity,
                  identity.isPrivate == isIncognito,
                  isIncognito || (profileID ?? "default") == identity.id else {
                model.showToast("Peek is unavailable for this browser profile.")
                return
            }
            if peek?.nativePage != nil {
                closePeek()
                if chromiumPeekClosing { queuedChromiumPeek = (url, profileID) }
                return
            }
            chromiumPeekTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    var backdrop: NSImage?
                    if let source = activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                        let navigation = source.state.navigationID
                        let data = try await source.captureVisible()
                        try Task.checkCancellation()
                        guard activeEnginePage?.adapter === source,
                              source.state.navigationID == navigation,
                              let image = NSImage(data: data) else { throw EnginePageError.unavailable }
                        backdrop = image
                    }
                    try Task.checkCancellation()
                    let native = try factory(url)
                    guard native.profile == identity else {
                        try? native.close()
                        throw EnginePageError.invalidRequest
                    }
                    peek = Peek(page: nil, profileID: profileID, nativePage: native, backdrop: backdrop)
                    chromiumPeekClosing = false
                } catch is CancellationError {
                } catch {
                    model.showToast("Could not open Peek: \(error.localizedDescription)")
                }
            }
            return
        }
        #else
        let page = makePage(profileID: profileID, context: .peek, loading: url)
        withMotion(.emphasized) { peek = Peek(page: page, profileID: profileID) }
        #endif
    }

    func closePeek() {
        #if BOAZ_CHROMIUM
        chromiumPeekTask?.cancel()
        chromiumPeekTask = nil
        queuedChromiumPeek = nil
        if let native = peek?.nativePage {
            guard !chromiumPeekClosing else { return }
            do { try native.close(); chromiumPeekClosing = true }
            catch { model.showToast(error.localizedDescription) }
            return
        }
        #endif
        withMotion(.emphasized) { peek = nil }
    }

    /// Keeps the peeked page alive and turns it into a Today tab. The peek's WebView has to be gone before a
    /// tab's WebView can host the same page, so the overlay closes without animation first.
    func promotePeek() {
        #if BOAZ_CHROMIUM
        if let native = peek?.nativePage {
            guard !chromiumPeekClosing,
                  native.state.lifecycle == .active,
                  let adapter = native.adapter as? ChromiumEnginePageAdapter else { return }
            let retainedPeek = peek
            adapter.detachNativeView()
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                peek = nil
                do { try adoptChromiumPage(native, active: true) }
                catch { peek = retainedPeek; model.showToast(error.localizedDescription) }
            }
            chromiumLayoutChanged?()
            return
        }
        #endif
        guard let peek, let page = peek.page, let url = page.url else { closePeek(); return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { self.peek = nil }
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            if isIncognito {
                openTab(url, title: page.title)
            } else if let tab = withMotion(.standard, {
                model.newTab(url, title: page.title, in: spaceID)
            }) {
                pages[tab.id] = page
                enginePages[tab.id] = wrapPage(page, profileID: peek.profileID)
                recency.append(tab.id)
                if let peekRouter, peekRouter.page == ObjectIdentifier(page) { peekRouter.target.context = .tab(tab.id) }
                PictureInPicture.controller(of: page)?.onRestore = { [weak browser = self] in
                    browser?.showTabReturningFromPictureInPicture(tab.id)
                }
                activate(tab)
            }
        }
    }

    // MARK: External

    func consumePendingURL() {
        guard !isIncognito else { return }
        if let id = model.pendingMainTabID {
            model.pendingMainTabID = nil
            if let tab = tab(id) { activate(tab) }
        }
        guard let url = model.pendingMainURL else { return }
        model.pendingMainURL = nil
        openTab(url)
    }
}
