import BoazKit
import Foundation

/// Writes a short on-device summary (`PageSummaryModel`) for each page `PageMemoryCapture` remembers, one page at a
/// time, in the background. Deferred while the model isn't ready, Low Power Mode is on, or the device is hot
/// (`PageSummaryModel.canRunNow`). Past the app-wide model rate limit, a language the on-device model can't
/// summarize, or any other failure, the page gets `PageMemoryExtractiveSummary` instead.
final class PageMemorySummarizer {
    static let shared = PageMemorySummarizer()

    private struct Item {
        let profileID: String
        let url: URL
        let title: String
        let excerpt: String
        let contentHash: String
    }

    private weak var store: BoazStore?
    private var queued: [Item] = []
    private var worker: Task<Void, Never>?
    /// How long to wait before checking again while the device can't run the model right now.
    private static let retryDelay: Duration = .seconds(30)

    func start(_ store: BoazStore) { self.store = store }

    /// Queues a page just remembered (new content) for a summary. A later queue for the same page replaces the
    /// earlier one, so only its newest content is ever summarized.
    func queue(profileID: String, url: URL, title: String, excerpt: String, contentHash: String) {
        guard !UITestMode.isActive else { return }
        queued.removeAll { $0.profileID == profileID && $0.url == url }
        queued.append(Item(profileID: profileID, url: url, title: title, excerpt: excerpt, contentHash: contentHash))
        guard worker == nil else { return }
        worker = Task {
            await drain()
            worker = nil
        }
    }

    private func drain() async {
        while let item = queued.first {
            guard PageSummaryModel.canRunNow() else {
                try? await Task.sleep(for: Self.retryDelay)
                continue
            }
            queued.removeFirst()
            guard let store else { return }
            let summary = await PageSummaryModel.summary(title: item.title, excerpt: item.excerpt)
            try? await store.setPageMemorySummary(profileID: item.profileID, url: item.url,
                                                  contentHash: item.contentHash, summary: summary)
        }
    }
}
