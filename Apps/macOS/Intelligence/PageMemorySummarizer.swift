import BoazKit
import Foundation

/// Writes a short on-device summary (`PageSummaryModel`) for each page `PageMemoryCapture` remembers, and for each new
/// state `PageStateCapture` reads, one at a time, in the background. A page's summary is deferred while the model
/// isn't ready, Low Power Mode is on, or the device is hot (`PageSummaryModel.canRunNow`); a state, whose text is
/// held only until it's summarized, is written at once, with the extractive summary when the model can't run. Past
/// the app-wide model rate limit, a language the on-device model can't summarize, or any other failure, it gets
/// `PageMemoryExtractiveSummary` instead.
final class PageMemorySummarizer {
    static let shared = PageMemorySummarizer()

    private struct Item {
        let profileID: String
        let url: URL
        let title: String
        let excerpt: String
        let contentHash: String
    }

    /// A state's text, kept in memory only until its summary is written.
    private struct StateItem {
        let profileID: String
        let spaceID: String?
        let url: URL
        let title: String
        let host: String
        let excerpt: String
        /// The page's whole visible text, for its addresses (`PageSummaryModel.withAddresses`).
        let visible: String?
        let previous: String?
        let fingerprint: PageMemoryStateFingerprint
        let capturedAt: Date
        let forgetCount: Int
    }

    private weak var store: BoazStore?
    private var retrieval: PageMemoryRetrieval?
    private var queued: [Item] = []
    private var states: [StateItem] = []
    private var worker: Task<Void, Never>?
    /// How long to wait before checking again while the device can't run the model right now.
    private static let retryDelay: Duration = .seconds(30)

    func start(_ store: BoazStore, retrieval: PageMemoryRetrieval) {
        self.store = store
        self.retrieval = retrieval
    }

    /// Queues a page just remembered (new content) for a summary. A later queue for the same page replaces the
    /// earlier one, so only its newest content is ever summarized.
    func queue(profileID: String, url: URL, title: String, excerpt: String, contentHash: String) {
        guard !UITestMode.isActive else { return }
        queued.removeAll { $0.profileID == profileID && $0.url == url }
        queued.append(Item(profileID: profileID, url: url, title: title, excerpt: excerpt, contentHash: contentHash))
        startWorker()
    }

    /// Queues a new state of a page for its summary; written as a new `PageMemoryState` unless a forget started
    /// since `forgetCount` was read.
    func queueState(profileID: String, spaceID: String?, url: URL, title: String, host: String, excerpt: String,
                    visible: String?, previous: String?, fingerprint: PageMemoryStateFingerprint, capturedAt: Date, forgetCount: Int) {
        guard !UITestMode.isActive else { return }
        states.append(StateItem(profileID: profileID, spaceID: spaceID, url: url, title: title, host: host,
                                excerpt: excerpt, visible: visible, previous: previous, fingerprint: fingerprint,
                                capturedAt: capturedAt, forgetCount: forgetCount))
        startWorker()
    }

    /// A forget dropped what these held: their text is never summarized.
    func dropStates() { states.removeAll() }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task {
            await drain()
            worker = nil
        }
    }

    private func drain() async {
        while !states.isEmpty || !queued.isEmpty {
            if !states.isEmpty {
                let item = states.removeFirst()
                guard let retrieval else { return }
                let summary = await PageSummaryModel.stateSummary(title: item.title, excerpt: item.excerpt,
                                                                  previous: item.previous,
                                                                  addressesFrom: item.visible)
                let added = try? await retrieval.rememberState(
                    profileID: item.profileID, spaceID: item.spaceID, url: item.url, title: item.title,
                    host: item.host, summary: summary, fingerprint: item.fingerprint, capturedAt: item.capturedAt,
                    unlessForgottenSince: item.forgetCount)
                if added == true { PageMemoryCapture.postChange() }
                continue
            }
            guard PageSummaryModel.canRunNow() else {
                try? await Task.sleep(for: Self.retryDelay)
                continue
            }
            let item = queued.removeFirst()
            guard let store else { return }
            let summary = await PageSummaryModel.summary(title: item.title, excerpt: item.excerpt)
            try? await store.setPageMemorySummary(profileID: item.profileID, url: item.url,
                                                  contentHash: item.contentHash, summary: summary)
        }
    }
}
