import BoazKit
import Foundation

/// Remember Pages I Read on the iPhone: a short summary of each page read here (`PageSummary`), synced through the
/// user's iCloud so Ask on the Mac knows it too. Only the summary is kept; the page's text stays in memory while it
/// is summarized and is never stored. Never for Incognito tabs (the capture gate, `AppModel.isPrivate` and the store
/// each refuse them). Works only while Boaz is in front, one page at a time, after the page has been in view for
/// `PageSummaryPolicy.dwell`, and only when there's a Mac to read it: the library lists one and syncs through iCloud
/// (never a sync folder, which is plain JSON). While iCloud is signed out, summaries wait here, bounded by the purge.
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

    func attach(_ model: AppModel) { self.model = model }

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
            pending.removeAll()
            documents.removeAll()
            worker?.cancel()
            worker = nil
            return
        }
        purge()
        tabIDs.forEach(queue)
    }

    /// Deletes summaries past `PageSummaryPolicy.retentionDays` (everywhere), even while this is off.
    func purge() {
        guard let store = model?.store else { return }
        Task {
            _ = try? await store.purgePageSummaries(
                before: .now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400))
            Self.postChange()
        }
    }

    func count() async -> Int {
        guard let model, let store = model.store else { return 0 }
        return (try? await store.pageSummaryCount(deviceID: model.deviceID)) ?? 0
    }

    /// Forgets every page read on this iPhone, here, in iCloud and on the Mac.
    func forget() async {
        guard let model, let store = model.store else { return }
        generation += 1
        pending.removeAll()
        documents.removeAll()
        try? await store.forgetPageSummaries(deviceID: model.deviceID)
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
        guard let model, AIFeatures.status != .unsupportedDevice,
              let sync = model.sync, sync.folderURL == nil,
              model.sidebar.devices.contains(where: { $0.platform == .macOS }) else { return false }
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
            let wait = next.settledAt.addingTimeInterval(PageSummaryPolicy.dwell).timeIntervalSinceNow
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
        guard let model, let store = model.store, let (tab, page) = model.summaryCandidate(item.tabID),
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
        if let written = try? await store.pageSummaryWrittenAt(profileID: tab.profileID, url: url),
           Date.now.timeIntervalSince(written) < PageSummaryPolicy.rewriteAfter { return }
        guard let text = await PageText.extract(from: page), isCurrent(generation, tab: tab, url: url) else { return }
        let title = text.title.isEmpty ? page.title : text.title
        let summary = await PageSummaryModel.summary(title: title,
                                                     excerpt: String(text.text.prefix(PageMemoryPolicy.maxExcerpt)))
        guard isCurrent(generation, tab: tab, url: url) else { return }
        try? await store.recordPageSummary(profileID: tab.profileID, deviceID: model.deviceID, url: url,
                                           title: title, summary: summary)
        Self.postChange()
    }

    /// Nothing was forgotten, Boaz is still in front and the page may still be kept.
    private func isCurrent(_ generation: Int, tab: SidebarItem, url: URL) -> Bool {
        generation == self.generation && isInForeground && !Task.isCancelled && canCapture(tab: tab, url: url)
    }
}
