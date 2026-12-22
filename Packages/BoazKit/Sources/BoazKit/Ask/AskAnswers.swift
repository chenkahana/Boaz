import Foundation

// MARK: - Clear matches

/// A question whose answer one title settles, like "which tab is a recipe" with "Red lentil soup recipe" open, is
/// answered without the model; the model takes the ambiguous ones, and a "no" from it is overruled by a clear match.
public enum AskClearMatch {
    public struct Candidate: Sendable, Equatable {
        public enum Place: Sendable, Equatable {
            case currentSpace
            case space(String)
            case favorites
            case visited
        }

        public let title: String
        public let place: Place
        /// The page's address; only `rows` reads it.
        public let address: String
        /// Its device and space, for a tab in another space or a visited page: the answer says them.
        public let origin: AskOrigin?

        public init(title: String, place: Place, address: String = "", origin: AskOrigin? = nil) {
            self.title = title
            self.place = place
            self.address = address
            self.origin = origin
        }

        var isTab: Bool { place != .visited }
    }

    /// The question's words that say what it's looking for: no function words, no "tab" or "page", stemmed.
    public static func contentWords(_ question: String) -> [String] {
        var seen = Set<String>()
        return words(question).filter { !stopwords.contains($0) }.map(stem).filter { seen.insert($0).inserted }
    }

    /// A question about which tab or page something is ("which tab is a recipe", "is there a page about lentils?"),
    /// rather than a request to open one or a question about what a page says.
    public static func isIdentification(_ question: String) -> Bool {
        let words = words(question)
        guard let first = words.first, words.contains(where: placeWords.contains), !asksAboutContent(words)
        else { return false }
        return questionStarts.contains(first) || question.contains("?")
    }

    /// A question to answer ("what is the address of that hotel?", "what time does it open?"), not a request to
    /// open something: its answer stays on screen instead of a tab opening over it.
    public static func isQuestion(_ question: String) -> Bool {
        let words = words(question)
        guard let first = words.first, !asksToOpen(words) else { return false }
        return questionStarts.contains(first) || question.contains("?")
    }

    /// "Open the hotel booking", "please show me the recipe", "can you open it?": an open verb that starts the
    /// request. One inside a question ("how long does the flight take?") is just a verb.
    private static func asksToOpen(_ words: [String]) -> Bool {
        words.drop(while: requestLeads.contains).first.map(openVerbs.contains) ?? false
    }

    /// "Summarize this page", "translate this", "what's the price here?": a request about the page on screen. Ask
    /// answers it from that page and never opens another tab or moves the window for it. Not when it names another
    /// tab ("summarize the tab with the flight to Paris") or asks to open something.
    public static func isAboutCurrentPage(_ question: String) -> Bool {
        let words = words(question)
        guard !asksToOpen(words) else { return false }
        let pairs = zip([""] + words, words)
        if pairs.contains(where: { placeWords.contains($1) && !deictic.contains($0) }) { return false }
        if words.contains("here") || pairs.contains(where: { deictic.contains($0) && placeWords.contains($1) }) {
            return true
        }
        return words.drop(while: requestLeads.contains).first.map(pageVerbs.contains) ?? false
    }

    static let deictic: Set<String> = ["this", "current"]
    static let pageVerbs: Set<String> = ["summarize", "summarise", "summary", "tldr", "explain", "translate"]

    static let openVerbs: Set<String> = ["open", "reopen", "show", "switch", "go", "take", "bring"]
    static let requestLeads: Set<String> = ["please", "can", "could", "would", "will", "you", "i", "help", "me", "just"]

    /// A tab or page described rather than asked about: "the tab with the flight to Paris", "my page about
    /// lentils", "tab where I booked the hotel". A clear match for all its words opens without the model.
    public static func isDescription(_ question: String) -> Bool {
        let words = words(question)
        guard words.count > 2, !asksAboutContent(words) else { return false }
        if ["the", "that", "my"].contains(words[0]) { return placeWords.contains(words[1]) }
        return placeWords.contains(words[0]) && ["with", "where", "about", "for"].contains(words[1])
    }

    /// "What does the tab say about parking": a question about what a page holds, which its title can't answer.
    private static func asksAboutContent(_ words: [String]) -> Bool {
        words.contains(where: contentVerbs.contains)
    }

    static let contentVerbs: Set<String> = ["say", "says", "said", "mention", "mentions", "mentioned"]

    /// The one candidate whose title holds the most content words, when it holds at least half of them (all of
    /// them with `allWords`) and no other candidate holds as many. A question about tabs looks at open tabs first,
    /// then at pages visited before: a closed tab is still "the tab with the flight to Paris".
    public static func winner(for question: String, among candidates: [Candidate], allWords: Bool = false) -> Int? {
        let wanted = contentWords(question)
        guard !wanted.isEmpty else { return nil }
        if words(question).contains(where: { $0 == "tab" || $0 == "tabs" }),
           let open = winner(wanted, among: candidates, allWords: allWords, where: \.isTab) {
            return open
        }
        return winner(wanted, among: candidates, allWords: allWords) { _ in true }
    }

    private static func winner(_ wanted: [String], among candidates: [Candidate], allWords: Bool,
                               where included: (Candidate) -> Bool) -> Int? {
        var best: (index: Int, score: Int)?
        var tied = false
        for (index, candidate) in candidates.enumerated() where included(candidate) {
            let title = Set(words(candidate.title).map(stem))
            let score = wanted.filter(title.contains).count
            guard score > 0 else { continue }
            if let current = best, score <= current.score {
                if score == current.score { tied = true }
                continue
            }
            best = (index, score)
            tied = false
        }
        guard let best, !tied, best.score * (allWords ? 1 : 2) >= wanted.count else { return nil }
        return best.index
    }

    /// The command bar's rows for `question`, as indexes into `candidates`, best first: the clear match (`winner`) on
    /// top, then by the content words each holds (3 in its title, 2 in its address), ties in the order given. Open
    /// tabs rank with the pages by the same score, and a row holding none of the words is left out: "JavaScript |
    /// MDN" is no answer to "the tab with the flight to Paris", however close page memory finds its meaning.
    public static func rows(for question: String, among candidates: [Candidate]) -> [Int] {
        let wanted = contentWords(question)
        let scores = candidates.map { candidate in
            let title = Set(words(candidate.title).map(stem)), address = Set(words(candidate.address).map(stem))
            return wanted.reduce(0) { $0 + (title.contains($1) ? 3 : 0) + (address.contains($1) ? 2 : 0) }
        }
        var order = candidates.indices.filter { scores[$0] > 0 }
            .sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
        if let top = winner(for: question, among: candidates), let index = order.firstIndex(of: top) {
            order.insert(order.remove(at: index), at: 0)
        }
        return order
    }

    /// Whether `question` is about the page titled `title`, the one the person is looking at: it says "this" or
    /// "here", asks to summarize or explain, or the title holds at least half of its content words. Only then does
    /// the model read that page: "what time is check-in at my hotel?" isn't about "The New York Times", and its
    /// text, read anyway, makes the model repeat it or fail.
    public static func isAbout(_ question: String, title: String) -> Bool {
        let words = words(question)
        guard !words.contains(where: pageWords.contains) else { return true }
        let wanted = contentWords(question)
        guard !wanted.isEmpty else { return true }
        let held = Set(Self.words(title).map(stem))
        return wanted.filter(held.contains).count * 2 >= wanted.count
    }

    static let pageWords: Set<String> = [
        "this", "here", "current", "summarize", "summarise", "summary", "tldr", "explain", "translate",
    ]

    /// Whether an answer says nothing matched: "There is no recipe tab.", "I couldn't find one."
    public static func denies(_ answer: String) -> Bool {
        answer.lowercased().contains(#/\b(no|none|nothing|not|cannot|unable)\b|n['’]t\b/#)
    }

    /// The deterministic answer naming `candidate`, and where it is when it has an `origin`: "… is open in Work on
    /// this Mac.", "… is open on your iPhone.", "You visited … in Personal on this Mac."
    public static func answer(for candidate: Candidate) -> String {
        let title = AskAnswerText.quoted(candidate.title)
        switch candidate.place {
        case .currentSpace: return "\(title) is open in this space."
        case .space(let name):
            return "\(title) is open \(candidate.origin?.phrase ?? "in \(AskAnswerText.isolated(name))")."
        case .favorites: return "\(title) is in your Favorites."
        case .visited: return "You visited \(title)\(candidate.origin.map { " \($0.phrase)" } ?? "")."
        }
    }

    static func shortTitle(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").clipped(to: 80)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// recipes → recipe, flights → flight, searches → search, stories → story.
    static func stem(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.count > 4, word.hasSuffix("es"),
           ["ch", "sh", "x", "ss", "z"].contains(where: { word.dropLast(2).hasSuffix($0) }) {
            return String(word.dropLast(2))
        }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    static let placeWords: Set<String> = ["tab", "tabs", "page", "pages", "site", "sites", "website", "websites"]

    static let questionStarts: Set<String> = [
        "which", "what", "whats", "where", "wheres", "is", "are", "was", "were", "do", "does", "did", "have", "has",
        "any", "can", "could",
    ]

    static let stopwords: Set<String> = placeWords.union([
        "a", "an", "the", "and", "or", "but", "of", "in", "on", "at", "to", "for", "from", "with", "about", "into",
        "by", "as", "is", "are", "was", "were", "be", "been", "am", "do", "does", "did", "have", "has", "had", "i",
        "me", "my", "mine", "we", "our", "us", "you", "your", "it", "its", "this", "that", "these", "those", "there",
        "here", "which", "what", "whats", "where", "wheres", "when", "who", "whose", "why", "how", "any", "some",
        "all", "one", "ones", "can", "could", "would", "should", "will", "may", "might", "must", "please", "just",
        "now", "currently", "right", "still", "also", "s", "t", "re", "ve", "ll", "d", "m", "not", "no", "open",
        "opened", "find", "show", "tell", "give", "know", "see", "saw", "look", "looked", "looking", "used", "use",
        "using", "get", "got", "go", "went", "called", "named", "titled", "like", "kind", "sort", "type", "thing",
        "something", "anything", "window", "link", "space", "spaces", "browser", "visited", "visit", "read",
        "earlier", "before", "recently", "last", "ago", "today", "yesterday",
    ])
}

// MARK: - Answer text

public enum AskAnswerText {
    /// The answer as the person sees it: every ledger id ("T2", "P1") becomes the title it was listed with, and an id
    /// with no title (one the model made up) goes, with the punctuation it leaves dangling.
    public static func naming(_ answer: String, title: (String) -> String?) -> String {
        var text = answer.replacing(#/[“"']?\b[TP][0-9]{1,3}\b[”"']?/#) { match in
            let id = match.output.trimmingCharacters(in: CharacterSet(charactersIn: "“”\"'"))
            return title(id).map(quoted) ?? ""
        }
        // A title the model wrote out itself, in quotes: isolated like the ones above, so a Hebrew title's dash and
        // closing quote stay in place inside an English sentence.
        text = text.replacing(#/["“]([^"“”\n\u{2068}\u{2069}]*[\p{Script=Hebrew}\p{Script=Arabic}][^"“”\n\u{2068}\u{2069}]*)["”]/#) {
            quoted(String($0.output.1))
        }
        text = text.replacing(#/\(\s*\)/#, with: "")
            .replacing(#/\s*,(\s*,)+/#, with: ",")
            .replacing(#/,\s*(?=[.!?]|$)/#, with: "")
            .replacing(#/[ \t]+([,.!?;:])/#) { $0.output.1 }
            .replacing(#/[ \t]{2,}/#, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Prompt echo

    /// The prompt of one turn: the context, fenced, then the question. The fence opens with an English line, so a
    /// prompt made of little but page text still passes Apple Intelligence's language check on English questions.
    public static func prompt(context: [String], question: String) -> String {
        "\(contextLead)\n\(contextStart)\n\(context.joined(separator: "\n\n"))\n\(questionStart) \(question)"
    }

    /// How every prompt starts, for `prewarm(promptPrefix:)`: the next turn starts with its tokens cached.
    public static let promptPrefix = "\(contextLead)\n\(contextStart)\n"

    static let contextLead = "Context for this question. Use it, but never repeat, quote or list it."
    static let contextStart = "<context>"
    static let contextEnd = "</context>"
    static let questionLead = "Question:"
    /// Where a prompt's context ends and its question starts.
    static let questionStart = "\(contextEnd)\n\n\(questionLead)"

    /// The answer without any part of the prompt the model repeated: the fenced context, any `<content>` block, and
    /// leading lines of the prompt (the date, the space, the listings, the question), when they hold at least one
    /// line only the prompt writes. Empty when the answer was nothing but the prompt.
    public static func withoutEcho(_ answer: String) -> String {
        var text = answer
        if let end = text.range(of: contextEnd, options: .backwards) { text = String(text[end.upperBound...]) }
        text = text.replacing(#/(?s)<content>.*?(?:</content>|\z)/#, with: "")
        var lines = text.components(separatedBy: .newlines)
        let echoed = lines.prefix { echoLine($0.trimmingCharacters(in: .whitespaces)) != nil }
        if echoed.contains(where: { echoLine($0.trimmingCharacters(in: .whitespaces)) == true }) {
            lines.removeFirst(echoed.count)
        }
        let answer = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // The question's "Question:" lead, answered in kind.
        guard answer.hasPrefix("Answer:") else { return answer }
        return answer.dropFirst("Answer:".count).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil for a line the prompt doesn't write; true for one only the prompt writes, false for one an answer could
    /// start with too ("Today is Monday…").
    private static func echoLine(_ line: String) -> Bool? {
        if line.isEmpty { return false }
        if [contextLead, contextStart, contextEnd, "<content>", "</content>", "No matching pages.", "No open tabs.",
            AskToolOutput.memoryOff].contains(line) { return true }
        if ["Open tabs:", "Visited pages that may match:", AskCarryOver.namedLead, AskCarryOver.earlierLead,
            questionLead, "The person asks:", "The person is looking at ", AskCarryOver.referentLead].contains(where: line.hasPrefix) { return true }
        if line.contains(#/^[TP][0-9]{1,3}\t/#) || line.contains(#/^(In|On) .+, [0-9]+( of [0-9]+)? open:$/#) { return true }
        if ["Today is ", "The current space is ", "Page memory is "].contains(where: line.hasPrefix) { return false }
        return nil
    }

    /// A tab or page title as an answer names it: in quotes, and isolated (FSI…PDI) so a Hebrew or Arabic title
    /// neither turns an English sentence right-to-left nor pulls its punctuation to the wrong side.
    public static func quoted(_ title: String) -> String {
        "“\(isolated(AskClearMatch.shortTitle(title)))”"
    }

    static func isolated(_ text: String) -> String {
        "\u{2068}\(text.filter { !bidiControls.contains($0) })\u{2069}"
    }

    private static let bidiControls = Set("\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")

    /// Longer answers show as plain text: parsing is bounded, and done once per answer, never in a view's body.
    static let maxRenderedLength = 4_000

    /// The answer as the panel shows it: the model's inline Markdown (`**bold**`, `*italic*`, `code`) rendered, list
    /// items ("* ", "- ", "+ ") shown as "• ", links and images left as plain text, and titles (`quoted`) kept
    /// verbatim, so a title with `*` or `_` stays as is.
    public static func rendered(_ answer: String) -> AttributedString {
        guard answer.count <= maxRenderedLength else { return AttributedString(answer) }
        let bulleted = answer.replacing(#/(?m)^([ \t]*)[*+\-][ \t]+/#) { "\($0.output.1)• " }
        let escaped = bulleted.replacing(#/\u{2068}[^\u{2069}]*\u{2069}/#) { match in
            match.output.replacing(#/[!-\/:-@\[-`{-~]/#) { "\\" + $0.output }
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: escaped, options: options) else { return AttributedString(answer) }
        let linked = text.runs.filter { $0.link != nil || $0.imageURL != nil }.map(\.range)
        for range in linked {
            text[range].link = nil
            text[range].imageURL = nil
        }
        return text
    }
}

// MARK: - Tab listing

/// "What tabs do I have open" is answered from the sidebar, not the model: every space, this one first, each with
/// its count and titles.
public enum AskTabListing {
    public struct Space: Sendable, Equatable {
        public let name: String
        public let isCurrent: Bool
        public let titles: [String]
        /// For another device's tabs: its device and space, which the answer names ("On your iPhone, 2 open: …").
        public let origin: AskOrigin?

        public init(name: String, isCurrent: Bool, titles: [String], origin: AskOrigin? = nil) {
            self.name = name
            self.isCurrent = isCurrent
            self.titles = titles
            self.origin = origin
        }
    }

    /// A question that asks for the open tabs and nothing narrower: "what tabs do I have open", "list my tabs",
    /// "which tabs are open?". One more word ("recipe", "Work", "about") and the model or a clear match takes it.
    public static func isListing(_ question: String) -> Bool {
        let words = AskClearMatch.words(question)
        guard let first = words.first, starts.contains(first), words.contains("tabs") else { return false }
        return words.allSatisfy { $0 == "tabs" || filler.contains($0) }
    }

    /// "In this space (Personal), 3 open: “A”, “B”, “C”. In Work, 2 open: “D”, “E”." Spaces without tabs are left
    /// out, except this one.
    public static func answer(_ spaces: [Space]) -> String {
        let current = spaces.first(where: \.isCurrent)
        var sentences: [String] = []
        if let current, current.titles.isEmpty {
            sentences.append("No tabs are open in this space (\(AskAnswerText.isolated(current.name))).")
        }
        for space in spaces.filter(\.isCurrent) + spaces.filter({ !$0.isCurrent }) where !space.titles.isEmpty {
            let place = space.isCurrent ? "In this space (\(AskAnswerText.isolated(space.name)))"
                : space.origin.map { $0.phrase.prefix(1).uppercased() + $0.phrase.dropFirst() }
                ?? "In \(AskAnswerText.isolated(space.name))"
            var list = space.titles.prefix(maxTitles).map(AskAnswerText.quoted).joined(separator: ", ")
            if space.titles.count > maxTitles { list += ", and \(space.titles.count - maxTitles) more" }
            sentences.append("\(place), \(space.titles.count) open: \(list).")
        }
        return sentences.isEmpty ? "You have no tabs open." : sentences.joined(separator: " ")
    }

    static let maxTitles = 8

    static let starts: Set<String> = ["what", "whats", "which", "list", "show", "how", "tell", "give", "can", "could"]

    static let filler: Set<String> = starts.union([
        "s", "me", "my", "all", "the", "of", "open", "opened", "do", "i", "have", "ve", "got", "are", "is", "there",
        "any", "currently", "now", "right", "please", "you", "many", "in", "this", "space", "here",
    ])
}

// MARK: - History listing

/// "Which tabs did I close", "what did I browse yesterday", "my history": a listing of the profile's history with
/// no topic word, so a question with one ("the tab I closed about recipes") stays the model's, which already
/// searches history for it (`candidates`). No model call, like `AskTabListing`.
public enum AskHistoryListing {
    public enum Period: Sendable, Equatable { case any, today, yesterday }

    /// The period `question` asks for, or nil when it isn't a history listing: no listing/closed/history word, a
    /// day word with no verb to pair it with, or any word outside the filler list (a topic).
    public static func match(_ question: String) -> Period? {
        let words = AskClearMatch.words(question)
        guard !words.isEmpty, words.allSatisfy(vocabulary.contains) else { return nil }
        let hasDay = words.contains("today") || words.contains("yesterday")
        guard words.contains(where: triggers.contains) || (hasDay && words.contains(where: verbs.contains))
        else { return nil }
        if words.contains("yesterday") { return .yesterday }
        if words.contains("today") { return .today }
        return .any
    }

    /// "Today you visited 5 pages you don't have open now: “A”, “B”, …, and N more. Pick one to open it again." /
    /// "Nothing in your history for yesterday." `titles` is already most recent first.
    public static func answer(_ titles: [String], period: Period) -> String {
        let when: String? = period == .today ? "today" : period == .yesterday ? "yesterday" : nil
        guard !titles.isEmpty else {
            return when.map { "Nothing in your history for \($0)." } ?? "Nothing in your history."
        }
        var list = titles.prefix(maxTitles).map(AskAnswerText.quoted).joined(separator: ", ")
        if titles.count > maxTitles { list += ", and \(titles.count - maxTitles) more" }
        let pages = titles.count == 1 ? "1 page" : "\(titles.count) pages"
        let visited = when.map { "\($0.prefix(1).uppercased() + $0.dropFirst()) you visited \(pages) you don't have open now" }
            ?? "You visited \(pages) you don't have open now"
        return "\(visited): \(list). Pick one to open it again."
    }

    /// The day `period` covers, as `since`..<`until`; `nil, nil` for `.any` (no bound).
    public static func range(for period: Period, now: Date = .now,
                             calendar: Calendar = .current) -> (since: Date?, until: Date?) {
        switch period {
        case .any: return (nil, nil)
        case .today: return (calendar.startOfDay(for: now), nil)
        case .yesterday:
            let startOfToday = calendar.startOfDay(for: now)
            return (calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday, startOfToday)
        }
    }

    static let maxTitles = 8

    static let triggers: Set<String> = ["closed", "close", "closes", "closing", "history"]
    static let verbs: Set<String> = ["browse", "browsed", "browsing", "look", "looked", "looking", "see", "saw", "seen"]

    static let vocabulary: Set<String> = triggers.union(verbs).union([
        "what", "whats", "which", "show", "list", "tell", "give", "can", "could", "do", "did", "have", "has", "had",
        "i", "me", "my", "mine", "you", "your", "is", "are", "was", "were", "the", "a", "an", "of", "at", "in", "on",
        "to", "from", "all", "any", "please", "recently", "recent", "now", "there", "s", "t", "ve", "re", "d", "m",
        "today", "yesterday", "tab", "tabs", "page", "pages",
    ])
}
