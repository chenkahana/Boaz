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

        public init(title: String, place: Place) {
            self.title = title
            self.place = place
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
        guard let first = words.first, words.contains(where: placeWords.contains) else { return false }
        return questionStarts.contains(first) || question.contains("?")
    }

    /// The one candidate whose title holds the most content words, when it holds at least half of them (all of
    /// them with `allWords`) and no other candidate holds as many. A question about tabs only looks at open tabs.
    public static func winner(for question: String, among candidates: [Candidate], allWords: Bool = false) -> Int? {
        let wanted = contentWords(question)
        guard !wanted.isEmpty else { return nil }
        let tabsOnly = words(question).contains { $0 == "tab" || $0 == "tabs" }
        var best: (index: Int, score: Int)?
        var tied = false
        for (index, candidate) in candidates.enumerated() where !tabsOnly || candidate.isTab {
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

    /// Whether an answer says nothing matched: "There is no recipe tab.", "I couldn't find one."
    public static func denies(_ answer: String) -> Bool {
        answer.lowercased().contains(#/\b(no|none|nothing|not|cannot|unable)\b|n['’]t\b/#)
    }

    /// The deterministic answer naming `candidate`.
    public static func answer(for candidate: Candidate) -> String {
        let title = AskAnswerText.quoted(candidate.title)
        switch candidate.place {
        case .currentSpace: return "\(title) is open in this space."
        case .space(let name): return "\(title) is open in \(AskAnswerText.isolated(name))."
        case .favorites: return "\(title) is in your Favorites."
        case .visited: return "You visited \(title)."
        }
    }

    static func shortTitle(_ title: String) -> String {
        let flat = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > 80 ? String(flat.prefix(79)) + "…" : flat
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
        text = text.replacing(#/\(\s*\)/#, with: "")
            .replacing(#/\s*,(\s*,)+/#, with: ",")
            .replacing(#/,\s*(?=[.!?]|$)/#, with: "")
            .replacing(#/[ \t]+([,.!?;:])/#) { $0.output.1 }
            .replacing(#/[ \t]{2,}/#, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// The answer as the panel shows it: the model's inline Markdown (`**bold**`, `*italic*`, `code`) rendered, links
    /// and images left as plain text, and titles (`quoted`) kept verbatim, so a title with `*` or `_` stays as is.
    public static func rendered(_ answer: String) -> AttributedString {
        guard answer.count <= maxRenderedLength else { return AttributedString(answer) }
        let escaped = answer.replacing(#/\u{2068}[^\u{2069}]*\u{2069}/#) { match in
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
