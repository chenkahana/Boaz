import BoazKit
import Foundation

/// Keeps the text of pages the user reads, while Page Memory is on (Settings › General › Page Memory; on by
/// default). Event-driven, as `PinnedTabNamer` is: one capture per document, after the page has been in view for a
/// while, one at a time, never for Incognito pages. Embedding and storage run on `PageMemoryRetrieval`'s actor, off
/// the main thread. A page whose content changed also queues `PageMemorySummarizer` for a fresh summary. This Mac's
/// page states sync as its entries (`PageSummary`); pages read on other devices arrive as theirs and are copied in
/// while memory is on (`ingest`).
final class PageMemoryCapture {
    static let shared = PageMemoryCapture()
    /// Posted after pages are remembered or forgotten, so Settings' count follows while it stays open.
    static let didChange = Notification.Name("BoazPageMemoryDidChange")
    /// Posted after deleted history left Boaz's own copy, so an open command bar stops offering it.
    static let didForgetHistory = Notification.Name("BoazDidForgetHistory")

    private(set) var retrieval: PageMemoryRetrieval?
    private var store: BoazStore?
    /// How long a page stays settled and in view before it is read.
    private static let dwell: TimeInterval = 1.5

    /// Whether pages are remembered and offered: the user turned it on, AI features show, and this isn't a UI test.
    var isEnabled: Bool { !UITestMode.isActive && Self.memoryEnabled && Self.aiFeaturesShown }

    private static var memoryEnabled: Bool {
        UserDefaults.standard.object(forKey: PageMemoryPolicy.enabledKey) as? Bool ?? PageMemoryPolicy.defaultEnabled
    }

    private static var aiFeaturesShown: Bool {
        UserDefaults.standard.object(forKey: AIFeatures.preferenceKey) as? Bool ?? true
    }

    static var retentionDays: Int {
        let days = UserDefaults.standard.integer(forKey: PageMemoryPolicy.retentionDaysKey)
        return days > 0 ? days : PageMemoryPolicy.defaultRetentionDays
    }

    static var excludedHosts: [String] {
        UserDefaults.standard.stringArray(forKey: PageMemoryPolicy.excludedHostsKey) ?? []
    }

    /// When the user last forgot other devices' pages here (Forget All, or Pages Read on Other Devices): a summary of
    /// a visit before it that reaches this Mac later (an upload that was still on its way) is deleted, not copied in.
    private static let summariesForgottenBeforeKey = "pageSummaryForgottenBefore"

    private var summaryWatch: Task<Void, Never>?

    /// Opens the memory over the library's store and drops what retention no longer keeps, then again every hour,
    /// so synced summaries leave iCloud 90 days on even while Boaz stays open.
    func start(_ model: MacModel) {
        guard retrieval == nil, let store = model.store else { return }
        self.store = store
        let retrieval = PageMemoryRetrieval(store: store, deviceID: model.deviceID)
        self.retrieval = retrieval
        guard !UITestMode.isActive else { return }
        PageMemorySummarizer.shared.start(store, retrieval: retrieval)
        purge()
        watchSyncedSummaries(store)
        purgeTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                self?.purge()
            }
        }
    }

    private var purgeTimer: Task<Void, Never>?

    /// Copies in other devices' summaries 2 s after the synced ones last changed.
    private func watchSyncedSummaries(_ store: BoazStore) {
        summaryWatch = Task { [weak self] in
            var debounce: Task<Void, Never>?
            do {
                for try await _ in store.pageSummaryUpdates() {
                    debounce?.cancel()
                    debounce = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        await self?.ingest()
                    }
                }
            } catch {}
        }
    }

    /// Copies the other devices' summaries that this Mac keeps into page memory, while memory is on; the rest wait in the
    /// table until it's turned back on (or expire). Those it won't keep are deleted everywhere.
    func ingest() async {
        guard isEnabled, let retrieval else { return }
        let cutoff = Date.now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        let forgotten = UserDefaults.standard.object(forKey: Self.summariesForgottenBeforeKey) as? Date
        let written = try? await retrieval.ingestSyncedSummaries(cutoff: cutoff, excludedHosts: Set(Self.excludedHosts),
                                                                 forgottenBefore: forgotten)
        if (written ?? 0) > 0 { Self.postChange() }
    }

    /// History deleted in Chromium goes from Boaz's own copy too, with what page memory kept of those pages.
    func forget(_ deletion: HistoryDeletion, in store: BoazStore?) {
        guard let store else { return }
        let retrieval = retrieval
        dropPendingReads { tabID in
            guard let tab = MacModel.shared.item(tabID), tab.profileID == deletion.profileID,
                  let url = (Self.openPage(tabID)?.url ?? tab.url)?.absoluteString else { return false }
            return deletion.urls.contains(url) || deletion.range != nil && deletion.rangeURLs?.contains(url) != false
        }
        Task {
            // Chromium reports a deletion once, so a failed one is tried again here.
            for attempt in 1...3 {
                do {
                    if let retrieval { try await retrieval.forget(deletion) } else { try await store.deleteHistory(deletion) }
                    break
                } catch {
                    guard attempt == 3 else { try? await Task.sleep(for: .seconds(attempt)); continue }
                    MacModel.shared.showToast("Some deleted history is still in Boaz. Clear browsing data to remove it.")
                }
            }
            Self.postChange()
            NotificationCenter.default.post(name: Self.didForgetHistory, object: nil)
        }
    }

    func purge() {
        guard let retrieval else { return }
        let days = Self.retentionDays
        Task {
            try? await retrieval.purge(retentionDays: days)
            Self.postChange()
        }
    }

    /// Pages remembered for the current space's profile, for the command bar, or for every profile but Incognito
    /// (`everyProfile`, for Ask), this space's first among equals; none while memory is off.
    func search(_ query: String, in space: Space?, limit: Int = 5, everyProfile: Bool = false) async -> [PageMemoryHit] {
        guard isEnabled, let retrieval, let space, query.count >= 3 else { return [] }
        return (try? await retrieval.search(query, profileID: everyProfile ? nil : space.profileID,
                                            preferSpaceID: space.id, limit: limit)) ?? []
    }

    /// The remembered passage of `profileID`'s page at `url` for `query` (`PageMemoryRetrieval.passage`); nil while
    /// memory is off.
    func passage(of url: URL, profileID: String, query: String) async -> String? {
        guard isEnabled, let retrieval else { return nil }
        return try? await retrieval.passage(of: url, profileID: profileID, query: query)
    }

    /// States of pages the user stayed on (`PageMemoryState`) in every profile but Incognito, for Ask; none while
    /// memory is off.
    func searchStates(_ query: String, limit: Int = 5) async -> [PageStateHit] {
        guard isEnabled, let retrieval, query.count >= 3 else { return [] }
        return (try? await retrieval.searchStates(query, profileID: nil, limit: limit)) ?? []
    }

    func count() async -> Int {
        guard let store else { return 0 }
        return (try? await store.pageMemoryCount()) ?? 0
    }

    /// Summaries of pages read on other devices that reached this Mac.
    func otherDevicesCount() async -> Int {
        guard let store, let deviceID = retrieval?.deviceID else { return 0 }
        let all = (try? await store.pageSummaryCount(deviceID: nil)) ?? 0
        return max(0, all - ((try? await store.pageSummaryCount(deviceID: deviceID)) ?? 0))
    }

    /// Forgets every page read on another device: here, in iCloud and on every device.
    func forgetOtherDevicesPages() async {
        guard let retrieval else { return }
        UserDefaults.standard.set(Date.now, forKey: Self.summariesForgottenBeforeKey)
        try? await retrieval.forgetSyncedSummaries()
        Self.postChange()
    }

    /// Forgets the pages read in a space, as after the space is deleted.
    @discardableResult
    func forget(spaceID: String) -> Task<Void, Never>? {
        guard let retrieval else { return nil }
        dropPendingReads { MacModel.shared.item($0).map { $0.spaceID == spaceID } ?? true }
        return Task {
            try? await retrieval.forget(spaceID: spaceID)
            Self.postChange()
        }
    }

    /// A host just added to Never Remember: its pages already synced are forgotten everywhere, and
    /// the states kept of its pages here.
    func forgetPages(onHost host: String) {
        guard let retrieval else { return }
        Task {
            // States first: a capture landing in between can't make an entry from a state that's gone.
            try? await retrieval.forgetStates(onHost: host)
            try? await retrieval.forgetSyncedSummaries(onHost: host)
            Self.postChange()
        }
    }

    /// Forgets every page, those read on other devices too, on every device.
    func forgetAll() async {
        guard let retrieval else { return }
        UserDefaults.standard.set(Date.now, forKey: Self.summariesForgottenBeforeKey)
        dropPendingReads()
        PageMemorySummarizer.shared.dropStates()
        try? await retrieval.forgetAll()
        Self.postChange()
    }

    /// Before a forget: a page still in its dwell, or being read, would be stored right after it. `matches` says
    /// which tabs' pages are forgotten (all without it); the others are still read.
    private func dropPendingReads(_ matches: ((String) -> Bool)? = nil) {
        generation += 1
        #if BOAZ_CHROMIUM
        if let matches {
            pending.removeAll { matches($0.tabID) }
            // The read under way stops with this forget: a page it doesn't cover is read again.
            if let reading, !matches(reading.tabID), !pending.contains(where: { $0.tabID == reading.tabID }) {
                pending.append(reading)
            }
            // A page left open isn't remembered again until it's visited again.
            for tab in MacModel.shared.sidebar.items where tab.kind == .tab {
                if let page = Self.openPage(tab.id), matches(tab.id) { forgotten[tab.id] = page }
            }
        } else {
            pending.removeAll()
        }
        PageStateCapture.shared.reset(matches ?? { _ in true })
        #endif
    }

    /// The document an open tab shows, and its address.
    private static func openPage(_ tabID: String) -> (document: String, url: URL?)? {
        #if BOAZ_CHROMIUM
        for browser in MacModel.shared.openBrowsers {
            guard let page = browser.cachedChromiumPage(for: tabID) else { continue }
            return ("\(page.handle):\(page.state.navigationID)", page.state.url)
        }
        #endif
        return nil
    }

    static func postChange() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Bumped by each forget, so a capture already reading a page doesn't put it back afterwards.
    private var generation = 0

    #if BOAZ_CHROMIUM
    private struct Pending {
        let tabID: String
        let document: String
        let settledAt: Date
        weak var page: ChromiumEnginePageAdapter?
        weak var browser: BrowserState?
    }

    /// The document each tab last queued, so a page's later events (its title, its favicon) don't queue it again.
    private var documents: [String: String] = [:]
    /// Oldest first; only a tab's latest document waits.
    private var pending: [Pending] = []
    /// The page being read now.
    private var reading: Pending?
    /// What each open tab showed when it was forgotten.
    private var forgotten: [String: (document: String, url: URL?)] = [:]
    private var worker: Task<Void, Never>?

    /// A tab's page settled (`BrowserState.followChromiumPage`). Queues its document for reading after the dwell.
    func pageSettled(tabID: String, page: ChromiumEnginePageAdapter, in browser: BrowserState) {
        guard retrieval != nil, canCapture(tabID: tabID, page: page, in: browser) else { return }
        let document = "\(page.handle):\(page.state.navigationID)"
        if let gone = forgotten[tabID] {
            if gone.document == document, gone.url == page.state.url { return }
            forgotten[tabID] = nil
        }
        PageStateCapture.shared.pageSettled(tabID: tabID, page: page, in: browser)
        guard documents[tabID] != document else { return }
        documents[tabID] = document
        pending.removeAll { $0.tabID == tabID }
        pending.append(Pending(tabID: tabID, document: document, settledAt: .now, page: page, browser: browser))
        guard worker == nil else { return }
        worker = Task {
            await drain()
            worker = nil
        }
    }

    func canCapture(tabID: String, page: ChromiumEnginePageAdapter, in browser: BrowserState) -> Bool {
        guard !UITestMode.isActive, let tab = browser.tab(tabID) else { return false }
        return PageMemoryPolicy.shouldCapture(
            url: page.state.url, isPrivate: page.profile.isPrivate || browser.isIncognito || browser.isPrivate(tab),
            profileID: tab.profileID, memoryEnabled: Self.memoryEnabled, aiFeaturesShown: Self.aiFeaturesShown,
            excludedHosts: Set(Self.excludedHosts))
    }

    private func drain() async {
        while let next = pending.first {
            let wait = next.settledAt.addingTimeInterval(Self.dwell).timeIntervalSinceNow
            if wait > 0 {
                // The head may change meanwhile (a newer document for its tab), so look again after waking.
                try? await Task.sleep(for: .seconds(wait))
                continue
            }
            pending.removeFirst()
            reading = next
            await capture(next)
            reading = nil
        }
    }

    private func capture(_ item: Pending) async {
        guard let retrieval, let store, let browser = item.browser, let page = item.page,
              browser.cachedChromiumPage(for: item.tabID) === page,
              "\(page.handle):\(page.state.navigationID)" == item.document else { return }
        let state = page.state
        // Not now, but the same document may settle again: its later events must queue it again.
        guard state.lifecycle == .active, !state.isLoading, state.loadFailure == nil else {
            documents[item.tabID] = nil
            return
        }
        // A page loaded or restored in the background is never read; it may be once a later load settles in view.
        guard browser.isInView(item.tabID) else {
            documents[item.tabID] = nil
            return
        }
        guard canCapture(tabID: item.tabID, page: page, in: browser), let tab = browser.tab(item.tabID),
              let url = state.url else {
            documents[item.tabID] = nil
            return
        }
        let generation = generation
        let forgetCount = await retrieval.forgetCount
        let profileID = tab.profileID
        let spaceID = tab.spaceID ?? browser.spaceID
        if let capturedAt = try? await store.pageMemoryCapturedAt(profileID: profileID, url: url),
           Date.now.timeIntervalSince(capturedAt) < PageMemoryPolicy.recaptureAfter {
            store.touchPageMemory(profileID: profileID, url: url)
            return
        }
        guard let text = try? await PageText.extractThrowing(from: page),
              generation == self.generation, canCapture(tabID: item.tabID, page: page, in: browser) else { return }
        let title = text.title.isEmpty ? state.title : text.title
        let excerpt = String(text.text.prefix(PageMemoryPolicy.maxExcerpt))
        let result = try? await retrieval.remember(profileID: profileID, spaceID: spaceID, url: url, title: title,
                                                    host: text.host, text: excerpt, unlessForgottenSince: forgetCount)
        if case .stored(let contentHash) = result {
            PageMemorySummarizer.shared.queue(profileID: profileID, url: url, title: title, excerpt: excerpt,
                                              contentHash: contentHash)
        }
        Self.postChange()
    }
    #endif
}
