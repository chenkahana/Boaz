import BoazKit
import Foundation

/// Keeps a summary of every state of a page the user stays on (`PageMemoryState`), while Page Memory is on. A tab's
/// document counts its in-view time (`BrowserState.isInView`, sampled every 2 s; not wall time); from 4 s on
/// (`PageMemoryStatePolicy.activeThreshold`) it's read, then again every 15 s of in-view time and after each
/// same-document navigation. A read whose content is the same as the page's latest state
/// (`PageMemoryStateFingerprint.isSameState`) only moves that state's `lastSeenAt`, with no model call; new content
/// goes to `PageMemorySummarizer` and becomes a new state. Never for Incognito, never on a Never Remember site
/// (`PageMemoryCapture.canCapture`). Fed by `PageMemoryCapture.pageSettled`.
final class PageStateCapture {
    static let shared = PageStateCapture()

    /// How often the tabs being followed are sampled.
    private static let tick: Duration = .seconds(2)
    /// Unchanged content confirms its state (`lastSeenAt`) in the store at most this often.
    private static let touchEvery: TimeInterval = 60

    #if BOAZ_CHROMIUM
    private struct Followed {
        let document: String
        var url: URL
        var dwell = PageMemoryStateDwell()
        /// The content of the state this tab last added or confirmed; a read the same as it needs no store lookup.
        var last: PageMemoryStateFingerprint?
        var confirmedAt: Date?
        weak var page: ChromiumEnginePageAdapter?
        weak var browser: BrowserState?
    }

    private var followed: [String: Followed] = [:]
    private var ticker: Task<Void, Never>?

    /// A tab's page settled. A new document starts counting from zero; the same document at a new address (a
    /// same-document navigation) keeps its time and is read again at the next sample.
    func pageSettled(tabID: String, page: ChromiumEnginePageAdapter, in browser: BrowserState) {
        guard let url = page.state.url else { return }
        let document = "\(page.handle):\(page.state.navigationID)"
        if var item = followed[tabID], item.document == document, item.page === page {
            guard !item.url.isSamePage(as: url) else { return }
            item.url = url
            item.last = nil
            item.confirmedAt = nil
            item.dwell.requestCheck()
            followed[tabID] = item
        } else {
            var item = Followed(document: document, url: url, page: page, browser: browser)
            item.dwell.sample(inView: browser.isInView(tabID), at: .now)
            followed[tabID] = item
        }
        guard ticker == nil else { return }
        ticker = Task {
            while !followed.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                await sample()
            }
            ticker = nil
        }
    }

    /// A forget: the pages of the tabs that match count from zero again, so nothing forgotten comes back before it's
    /// viewed anew.
    func reset(_ matches: (String) -> Bool) { followed = followed.filter { !matches($0.key) } }

    private func sample() async {
        guard PageMemoryCapture.shared.isEnabled else {
            followed.removeAll()
            return
        }
        let now = Date.now
        for (tabID, var item) in followed {
            guard let browser = item.browser, let page = item.page, browser.cachedChromiumPage(for: tabID) === page,
                  "\(page.handle):\(page.state.navigationID)" == item.document else {
                followed[tabID] = nil
                continue
            }
            let state = page.state
            let settled = state.lifecycle == .active && !state.isLoading && state.loadFailure == nil
            item.dwell.sample(inView: settled && browser.isInView(tabID), at: now)
            followed[tabID] = item
        }
        for tabID in followed.keys where followed[tabID]?.dwell.isDue == true {
            followed[tabID]?.dwell.didCheck()
            await read(tabID)
        }
    }

    private func read(_ tabID: String) async {
        let capture = PageMemoryCapture.shared
        guard let item = followed[tabID], let browser = item.browser, let page = item.page,
              let retrieval = capture.retrieval, let store = browser.model.store,
              browser.isInView(tabID), capture.canCapture(tabID: tabID, page: page, in: browser),
              let tab = browser.tab(tabID), let url = page.state.url else { return }
        let forgetCount = await retrieval.forgetCount
        guard let text = try? await PageText.extractThrowing(from: page),
              followed[tabID]?.document == item.document, page.state.url == url,
              capture.canCapture(tabID: tabID, page: page, in: browser) else { return }
        let excerpt = String(text.text.prefix(PageMemoryPolicy.maxExcerpt))
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let fingerprint = PageMemoryStateFingerprint(text: excerpt)
        let now = Date.now
        // Cheap first: the state this tab last added or confirmed, then the page's latest state in the store.
        if let last = item.last, last.isSameState(as: fingerprint),
           let confirmedAt = item.confirmedAt, now.timeIntervalSince(confirmedAt) < Self.touchEvery {
            return
        }
        let profileID = tab.profileID
        let unchanged = (try? await retrieval.touchState(profileID: profileID, url: url, fingerprint: fingerprint,
                                                         at: now)) ?? false
        guard followed[tabID]?.document == item.document else { return }
        if followed[tabID]?.last == nil || !unchanged { followed[tabID]?.last = fingerprint }
        followed[tabID]?.confirmedAt = now
        guard !unchanged else { return }
        let previous = try? await store.latestPageState(profileID: profileID, url: url)?.summary
        // The reader excerpt drops text outside paragraphs, often where a page keeps its address.
        let visible = (try? await ChromiumTextTransfer.read(
            from: page, body: "return document.body ? document.body.innerText : '';"))
            .map { String($0.prefix(PageMemoryPolicy.maxExcerpt)) }
        guard followed[tabID]?.document == item.document, page.state.url == url else { return }
        let title = text.title.isEmpty ? page.state.title : text.title
        PageMemorySummarizer.shared.queueState(
            profileID: profileID, spaceID: tab.spaceID ?? browser.spaceID, url: url, title: title, host: text.host,
            excerpt: excerpt, visible: visible, previous: previous, fingerprint: fingerprint, capturedAt: now,
            forgetCount: forgetCount)
    }
    #endif
}
