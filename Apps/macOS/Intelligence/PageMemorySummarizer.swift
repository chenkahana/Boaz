import BoazKit
import Foundation
import FoundationModels

/// Writes a short on-device summary for each page `PageMemoryCapture` remembers, one page at a time, in the
/// background: 2-3 plain sentences keeping concrete facts (names, dates, times, prices, places). Deferred — not
/// even attempted — while the model isn't ready, Low Power Mode is on, or the device is hot (`canRunNow`); a page
/// skipped this way stays without a summary until its content changes and it's captured again. A language the
/// on-device model can't summarize, or any other failure, falls back to `PageMemoryExtractiveSummary` instead.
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
    /// How long one page's summary may take before it's given up on (falling back to the extractive summary).
    private static let perPageTimeout: Duration = .seconds(20)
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

    /// The model is ready, and the device isn't straining: never run a 20 s on-device request on battery saver or
    /// while already hot.
    private static func canRunNow() -> Bool {
        AIFeatures.pageModel.availability == .available
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState != .serious
            && ProcessInfo.processInfo.thermalState != .critical
    }

    private func drain() async {
        while let item = queued.first {
            guard Self.canRunNow() else {
                try? await Task.sleep(for: Self.retryDelay)
                continue
            }
            queued.removeFirst()
            guard let store else { return }
            let summary = await Self.summary(title: item.title, excerpt: item.excerpt)
            try? await store.setPageMemorySummary(profileID: item.profileID, url: item.url,
                                                  contentHash: item.contentHash, summary: summary)
        }
    }

    // MARK: Summarizing

    private static let instructions = """
        You write a short summary of a web page for someone's own notes about pages they've read. Use only facts \
        stated in the page. Keep concrete details it mentions: names, dates, times, prices and places (for \
        example, a hotel's check-in time). Write two to three plain sentences. Don't add opinions or outside \
        knowledge.
        \(AIFeatures.untrustedContentRule)
        """

    /// The model's summary, or the extractive fallback when the model can't write one (an unsupported language,
    /// a timeout, or any other failure) or returns nothing.
    static func summary(title: String, excerpt: String) async -> String {
        let fallback = PageMemoryExtractiveSummary.make(title: title, excerpt: excerpt)
        guard canRunNow() else { return fallback }
        let prompt = """
            \(AIFeatures.delimited("Title: \(title)\n\n\(excerpt)"))

            Write a two to three sentence summary of the page above.
            """
        do {
            let session = LanguageModelSession(model: AIFeatures.pageModel, instructions: instructions)
            let reply = try await withTimeout(perPageTimeout) { try await session.respond(to: prompt).content }
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? fallback : trimmed
        } catch {
            return fallback
        }
    }

    private enum TimeoutError: Error { case timedOut }

    /// Races `operation` against `duration`; throws `TimeoutError` if the deadline wins.
    private static func withTimeout<T: Sendable>(_ duration: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: duration)
                throw TimeoutError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw TimeoutError.timedOut }
            return result
        }
    }
}
