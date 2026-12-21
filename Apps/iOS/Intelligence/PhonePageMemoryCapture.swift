import BoazKit
import Foundation

/// Remember Pages I Read on the iPhone: a state of each page read here (`PageMemoryState`, its summary and a
/// fingerprint of its text), whose entry (`PageSummary`) syncs through the user's iCloud so Ask on every device knows
/// it too; other devices' entries are copied into this iPhone's page memory for its own Ask (`ingest`). Only the
/// summary is kept; the page's text stays in memory while it is fingerprinted and summarized and is never stored.
/// Content already kept only moves its state's last visit, with no model call. Never for Incognito tabs (the capture
/// gate, `AppModel.isPrivate` and the store each refuse them). Works only while Boaz is in front, one page at a time,
/// after the page has been in view for `PageMemoryStatePolicy.activeThreshold`. Entries never travel by a sync
/// folder (plain JSON); while iCloud is signed out, they wait here, bounded by the purge.
final class PhonePageMemoryCapture {
    /// Posted after summaries are written or forgotten, so Settings' count follows while it stays open.
    static let didChange = Notification.Name("BoazPhonePageMemoryDidChange")

    private struct Pending {
        let tabID: String
        let document: String
        let settledAt: Date
    }

    private weak var model: AppModel?
    /// The document each tab last queued, so the same page isn't queued again while it stays in view.
    private var documents: [String: String] = [:]
    /// Oldest first; only a tab's latest document waits.
    private var pending: [Pending] = []
    private var worker: Task<Void, Never>?
    private var workerRun = 0
    private var isInForeground = true
    /// Bumped by Forget, so a summary already being made isn't stored afterwards.
    private var generation = 0
    /// This iPhone's page memory, for capture and Ask; nil until the library opens (`start`).
    private(set) var retrieval: PageMemoryRetrieval?
    private var summaryWatch: Task<Void, Never>?

    func attach(_ model: AppModel) { self.model = model }

    /// Opens the memory over the library's store, drops what retention no longer keeps, and copies in other
    /// devices' entries 2 s after the synced ones last changed.
    func start() {
        guard retrieval == nil, let model, let store = model.store else { return }
        retrieval = PageMemoryRetrieval(store: store, deviceID: model.deviceID)
        prepareHebrew(downloadIfNeeded: false)
        purge()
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

    func prepareHebrew(downloadIfNeeded: Bool, retry: Bool = false) {
        guard isInForeground, Self.memoryEnabled, Self.aiFeaturesShown, let retrieval else { return }
        PageMemoryHebrewSetup.shared.setup(retrieval: retrieval, downloadIfNeeded: downloadIfNeeded, retry: retry,
                                           enabled: { [weak self] in
            self?.isInForeground == true && Self.memoryEnabled && Self.aiFeaturesShown
        })
    }

    /// Copies other devices' entries of the last `PageSummaryPolicy.retentionDays` into page memory, while memory
    /// is on; the rest wait in the table until it's turned back on (or expire).
    func ingest() async {
        guard Self.memoryEnabled, Self.aiFeaturesShown, let retrieval else { return }
        let cutoff = Date.now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400)
        let forgottenBefore = UserDefaults.standard.object(forKey: Self.forgottenBeforeKey) as? Date
        let written = try? await retrieval.ingestSyncedSummaries(cutoff: cutoff, excludedHosts: [],
                                                                 forgottenBefore: forgottenBefore)
        if (written ?? 0) > 0 { Self.postChange() }
    }

    /// When the user last forgot every page here (Forget All Pages): an entry of a visit before it that reaches this
    /// iPhone later (another device's upload still on its way) is deleted, not copied in.
    private static let forgottenBeforeKey = "pageSummaryForgottenBefore"

    static var memoryEnabled: Bool {
        UserDefaults.standard.object(forKey: PageMemoryPolicy.enabledKey) as? Bool ?? PageMemoryPolicy.defaultEnabled
    }

    private static var aiFeaturesShown: Bool {
        UserDefaults.standard.object(forKey: AIFeatures.preferenceKey) as? Bool ?? true
    }

    /// A tab committed a load, changed address on its own, or came into view: its page is read after the dwell.
    func queue(_ tabID: String) {
        guard isInForeground, let model, let (tab, page) = model.summaryCandidate(tabID), let url = page.url,
              canCapture(tab: tab, url: url) else { return }
        let document = Self.document(url)
        guard documents[tabID] != document else { return }
        documents[tabID] = document
        pending.removeAll { $0.tabID == tabID }
        pending.append(Pending(tabID: tabID, document: document, settledAt: .now))
        startWorker()
    }

    /// Leaving Boaz drops what waits and stops what runs; coming back purges and reads the pages in view again.
    func sceneDidChange(isActive: Bool, inView tabIDs: some Sequence<String>) {
        isInForeground = isActive
        guard isActive else {
            PageMemoryHebrewSetup.shared.pauseMigration()
            pending.removeAll()
            documents.removeAll()
            worker?.cancel()
            worker = nil
            return
        }
        purge()
        prepareHebrew(downloadIfNeeded: false)
        tabIDs.forEach(queue)
    }

    /// Deletes states, copies and entries past `PageSummaryPolicy.retentionDays` (entries everywhere), even while
    /// this is off.
    func purge() {
        guard let retrieval else { return }
        Task {
            try? await retrieval.purge(retentionDays: PageSummaryPolicy.retentionDays)
            Self.postChange()
        }
    }

    func count() async -> Int {
        guard let model, let store = model.store else { return 0 }
        return (try? await store.pageSummaryCount(deviceID: model.deviceID)) ?? 0
    }

    /// Every entry this iPhone holds, its own and other devices'.
    func totalCount() async -> Int {
        guard let model, let store = model.store else { return 0 }
        return (try? await store.pageSummaryCount(deviceID: nil)) ?? 0
    }

    /// Forgets every page read on this iPhone: its states here, and its entries here, in iCloud and on the Mac.
    func forget() async {
        guard let retrieval else { return }
        generation += 1
        pending.removeAll()
        documents.removeAll()
        try? await retrieval.forgetPagesReadHere()
        Self.postChange()
    }

    /// Forgets every page, wherever it was read: this iPhone's states and copies, and every entry, here, in iCloud and
    /// on the user's other devices.
    func forgetAll() async {
        guard let retrieval else { return }
        UserDefaults.standard.set(Date.now, forKey: Self.forgottenBeforeKey)
        generation += 1
        pending.removeAll()
        documents.removeAll()
        try? await retrieval.forgetAll()
        Self.postChange()
    }

    // MARK: Private

    private static func postChange() { NotificationCenter.default.post(name: didChange, object: nil) }

    private static func document(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url?.absoluteString ?? url.absoluteString
    }

    private func canCapture(tab: SidebarItem, url: URL) -> Bool {
        guard let model, AIFeatures.status != .unsupportedDevice else { return false }
        return PageMemoryPolicy.shouldCapture(url: url, isPrivate: model.isPrivate(tab), profileID: tab.profileID,
                                              memoryEnabled: Self.memoryEnabled, aiFeaturesShown: Self.aiFeaturesShown,
                                              excludedHosts: [])
    }

    private func startWorker() {
        guard worker == nil else { return }
        workerRun += 1
        let run = workerRun
        worker = Task {
            await drain()
            if run == workerRun { worker = nil }
        }
    }

    private func drain() async {
        while !Task.isCancelled, let next = pending.first {
            let wait = next.settledAt.addingTimeInterval(PageMemoryStatePolicy.activeThreshold).timeIntervalSinceNow
            if wait > 0 {
                // The head may change meanwhile (a newer document for its tab), so look again after waking.
                try? await Task.sleep(for: .seconds(wait))
                continue
            }
            pending.removeFirst()
            await capture(next)
        }
    }

    private func capture(_ item: Pending) async {
        guard let model, let retrieval, let (tab, page) = model.summaryCandidate(item.tabID),
              let url = page.url, Self.document(url) == item.document else { return }
        // Still loading: give it another dwell.
        if page.isLoading {
            pending.append(Pending(tabID: item.tabID, document: item.document, settledAt: .now))
            return
        }
        // Off screen or failed: not now, but it may be once it shows again.
        guard model.isShowing(item.tabID), model.loadFailures[item.tabID] == nil, canCapture(tab: tab, url: url) else {
            documents[item.tabID] = nil
            return
        }
        let generation = generation
        let forgetCount = await retrieval.forgetCount
        guard let text = await PageText.extract(from: page), isCurrent(generation, tab: tab, url: url) else { return }
        let excerpt = String(text.text.prefix(PageMemoryPolicy.maxExcerpt))
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let fingerprint = PageMemoryStateFingerprint(text: excerpt)
        let now = Date.now
        // Content already kept: only its state's last visit moves (and its entry's, at most once a day).
        if (try? await retrieval.touchState(profileID: tab.profileID, url: url, fingerprint: fingerprint, at: now))
            == true { return }
        let title = text.title.isEmpty ? page.title : text.title
        let previous = try? await model.store?.latestPageState(profileID: tab.profileID, url: url)?.summary
        // The reader excerpt drops text outside paragraphs, often where a page keeps its address.
        let visible = await VisibleText.extract(from: page)
        let summary = await PageSummaryModel.stateSummary(title: title, excerpt: excerpt, previous: previous,
                                                          addressesFrom: visible)
        guard isCurrent(generation, tab: tab, url: url) else { return }
        try? await retrieval.rememberState(profileID: tab.profileID, spaceID: tab.spaceID, url: url, title: title,
                                           host: text.host, summary: summary, fingerprint: fingerprint,
                                           capturedAt: now, unlessForgottenSince: forgetCount)
        Self.postChange()
    }

    /// Nothing was forgotten, Boaz is still in front and the page may still be kept.
    private func isCurrent(_ generation: Int, tab: SidebarItem, url: URL) -> Bool {
        generation == self.generation && isInForeground && !Task.isCancelled && canCapture(tab: tab, url: url)
    }
}
