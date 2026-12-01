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
        they've read. Use only facts stated in the page. Keep the relevant details exactly as written: names (of \
        places, hotels, businesses and products), prices, times, dates, numbers, street addresses and phone numbers \
        (for example, each flight's price and times, or a hotel's address). When an earlier summary of the same page \
        is given, say what changed. Write three to five plain sentences. Don't add opinions or outside knowledge.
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
    /// when there is one, with the street addresses in `addressesFrom` (the excerpt when nil). Same rate limit and
    /// fallback as `summary`.
    static func stateSummary(title: String, excerpt: String, previous: String?,
                             addressesFrom fullText: String? = nil) async -> String {
        let earlier = previous.map { "Earlier summary of this page:\n\(AIFeatures.delimited($0))\n\n" } ?? ""
        let prompt = """
            \(earlier)The page now:
            \(AIFeatures.delimited("Title: \(title)\n\n\(excerpt)"))

            Write a three to five sentence summary of what the page shows now.
            """
        let summary = await respond(prompt, instructions: stateInstructions,
                                    fallback: PageMemoryExtractiveSummary.makeState(title: title, excerpt: excerpt))
        return withAddresses(summary, from: fullText ?? excerpt)
    }

    /// The page's street addresses the summary left out, put first (Ask's snippets keep a summary's start; its last
    /// sentences give way when it's long), so "the address of that hotel" can still be answered from it alone.
    static func withAddresses(_ summary: String, from excerpt: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) else {
            return summary
        }
        var added = ""
        for match in detector.matches(in: excerpt, range: NSRange(excerpt.startIndex..., in: excerpt)) {
            guard let range = Range(match.range, in: excerpt) else { continue }
            let address = excerpt[range].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let street = match.addressComponents?[.street] ?? address
            guard !summary.localizedCaseInsensitiveContains(street), !added.localizedCaseInsensitiveContains(street),
                  added.count + address.count <= 200 else { continue }
            added += "Address: \(address). "
        }
        guard !added.isEmpty else { return summary }
        var kept = String(summary.prefix(PageSummaryPolicy.maxSummary - added.count))
        if kept.count < summary.count, let end = kept.lastIndex(where: { ".!?".contains($0) }) {
            kept = String(kept[...end])
        }
        return added + kept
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
