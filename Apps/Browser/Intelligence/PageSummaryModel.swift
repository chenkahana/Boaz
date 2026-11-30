import BoazKit
import Foundation
import FoundationModels

/// A page's 2-3 sentence summary from the on-device model, keeping concrete facts (names, dates, times, prices,
/// places). Shared by the Mac's page memory (`PageMemorySummarizer`) and the iPhone's synced summaries
/// (`PhonePageMemoryCapture`). Both are on by default, so model summaries are rate limited app-wide
/// (`SummaryRateLimit`); past the limit, while the model isn't ready, on Low Power Mode or when the device is hot,
/// a language the model can't summarize, or any failure, the extractive summary is used instead.
enum PageSummaryModel {
    private static var budget = SummaryRateLimit()

    /// How long one page's summary may take before it's given up on (falling back to the extractive summary).
    private static let perPageTimeout: Duration = .seconds(20)

    /// The model is ready, and the device isn't straining: never run a 20 s on-device request on battery saver or
    /// while already hot.
    static func canRunNow() -> Bool {
        AIFeatures.pageModel.availability == .available
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState != .serious
            && ProcessInfo.processInfo.thermalState != .critical
    }

    private static let instructions = """
        You write a short summary of a web page for someone's own notes about pages they've read. Use only facts \
        stated in the page. Keep concrete details it mentions: names, dates, times, prices and places (for \
        example, a hotel's check-in time). Write two to three plain sentences. Don't add opinions or outside \
        knowledge.
        \(AIFeatures.untrustedContentRule)
        """

    /// For one state of a page the person stayed on (`PageMemoryState`): what it showed at that moment, so a later
    /// question ("the cheapest price I saw") can be answered from the summary alone.
    private static let stateInstructions = """
        You write a short summary of what a web page showed at one moment, for someone's own notes about pages \
        they've read. Use only facts stated in the page. Keep the relevant details exactly as written: names, \
        prices, times, dates, numbers and places (for example, each flight's price and times). When an earlier \
        summary of the same page is given, say what changed. Write three to five plain sentences. Don't add \
        opinions or outside knowledge.
        \(AIFeatures.untrustedContentRule)
        """

    /// The model's summary, or the extractive fallback when the model can't or may not write one now, or returns
    /// nothing.
    static func summary(title: String, excerpt: String) async -> String {
        let prompt = """
            \(AIFeatures.delimited("Title: \(title)\n\n\(excerpt)"))

            Write a two to three sentence summary of the page above.
            """
        return await respond(prompt, instructions: instructions,
                             fallback: PageMemoryExtractiveSummary.make(title: title, excerpt: excerpt))
    }

    /// A page state's 3-5 sentence summary, saying what changed since `previous` (the page's last state's summary)
    /// when there is one. Same rate limit and fallback as `summary`.
    static func stateSummary(title: String, excerpt: String, previous: String?) async -> String {
        let earlier = previous.map { "Earlier summary of this page:\n\(AIFeatures.delimited($0))\n\n" } ?? ""
        let prompt = """
            \(earlier)The page now:
            \(AIFeatures.delimited("Title: \(title)\n\n\(excerpt)"))

            Write a three to five sentence summary of what the page shows now.
            """
        return await respond(prompt, instructions: stateInstructions,
                             fallback: PageMemoryExtractiveSummary.makeState(title: title, excerpt: excerpt))
    }

    private static func respond(_ prompt: String, instructions: String, fallback: String) async -> String {
        guard canRunNow(), budget.take() else { return fallback }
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
