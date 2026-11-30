import Foundation

// MARK: - Tool policy

/// The only tools Ask can ever run. Closed: adding one is a code change and a review, never a runtime act.
public enum AskToolName: String, CaseIterable, Sendable {
    case searchBrowsingMemory
    case readActivePage
    case listTabs
    case openTab
}

public enum AskPolicyError: Error, Equatable {
    case notAllowed(String)
    case duplicate(String)
}

/// The tool set of one session. Its only initializer rejects any name outside `AskToolName`; it has no mutators.
public struct AskToolRegistry: Sendable, Equatable {
    public let names: [AskToolName]

    public init(names rawNames: [String]) throws {
        var seen = Set<AskToolName>()
        var resolved: [AskToolName] = []
        for raw in rawNames {
            guard let name = AskToolName(rawValue: raw) else { throw AskPolicyError.notAllowed(raw) }
            guard seen.insert(name).inserted else { throw AskPolicyError.duplicate(raw) }
            resolved.append(name)
        }
        names = resolved
    }

    /// All four tools, in declaration order. Every real Ask session uses this.
    public static let standard = try! AskToolRegistry(names: AskToolName.allCases.map(\.rawValue))

    public func allows(_ name: String) -> Bool {
        guard let toolName = AskToolName(rawValue: name) else { return false }
        return names.contains(toolName)
    }
}

// MARK: - Ledger

/// What `openTab` may open: only something this conversation listed. Never a bare URL.
public enum AskTarget: Hashable, Sendable {
    case tab(id: String)
    case page(url: URL, title: String)
}

/// Issues short ids ("T1", "P1") for listed tabs/pages and resolves only those. One open per turn.
///
/// Ids are always generated here, never taken from tool or page content, so a resolved id can never be a URL an
/// injected page suggested: `resolve` only ever matches something `issue` handed out.
public struct AskLedger: Sendable {
    private var idsByTarget: [AskTarget: String] = [:]
    private var targetsByID: [String: AskTarget] = [:]
    private var nextTabIndex = 1
    private var nextPageIndex = 1
    private var openClaimedThisTurn = false

    public init() {}

    /// Same target → same id, so repeated listings (e.g. across turns) stay stable.
    @discardableResult
    public mutating func issue(_ target: AskTarget) -> String {
        if let existing = idsByTarget[target] { return existing }
        let id: String
        switch target {
        case .tab:
            id = "T\(nextTabIndex)"
            nextTabIndex += 1
        case .page:
            id = "P\(nextPageIndex)"
            nextPageIndex += 1
        }
        idsByTarget[target] = id
        targetsByID[id.uppercased()] = target
        return id
    }

    /// Trims and case-folds `id`, then looks it up among ids this ledger has issued. Anything else, a URL included,
    /// resolves to nil.
    public func resolve(_ id: String) -> AskTarget? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return targetsByID[key]
    }

    /// Call at the start of each turn to reset the one-open-per-turn claim. Issued ids are kept.
    public mutating func beginTurn() {
        openClaimedThisTurn = false
    }

    /// True the first time it's called in a turn, false after — enforces "one open per turn".
    public mutating func claimOpen() -> Bool {
        guard !openClaimedThisTurn else { return false }
        openClaimedThisTurn = true
        return true
    }
}

// MARK: - Untrusted content

public enum UntrustedContent {
    /// Wraps untrusted text (page text, tab titles, anything that came from a website) in `<content>…</content>`
    /// markers, so there is always exactly one pair.
    ///
    /// Neutralizes rather than strips: every `<` and `>` in the text is replaced with a lookalike character, so no
    /// marker — any case, any spacing, nested inside another one so a single-pass strip would reconstruct it
    /// (`"<con<content>tent>"` stripping `<content>` once leaves `<content>` again) — can ever survive or be
    /// rebuilt in the body. The only real `<content>`/`</content>` pair in the output is the one this function
    /// adds.
    public static func delimited(_ text: String) -> String {
        let neutralized = text
            .replacingOccurrences(of: "<", with: "‹")
            .replacingOccurrences(of: ">", with: "›")
        return "<content>\n\(neutralized)\n</content>"
    }
}

// MARK: - Tool-output formatting

public struct AskTabSummary: Sendable {
    public let tabID: String
    public let title: String
    public let host: String
    public let spaceName: String
    public let lastActiveAt: Date?
    /// The remembered text of the tab's page around the query, when page memory has it.
    public let snippet: String?
    /// Whether the tab is in the space the person asked from; those tabs are listed first, as "this space".
    public let isCurrentSpace: Bool
    /// How many tabs the tab's space has open, listed or not; nil when unknown.
    public let spaceTabCount: Int?

    public init(tabID: String, title: String, host: String, spaceName: String, lastActiveAt: Date?,
                snippet: String? = nil, isCurrentSpace: Bool = false, spaceTabCount: Int? = nil) {
        self.tabID = tabID
        self.title = title
        self.host = host
        self.spaceName = spaceName
        self.lastActiveAt = lastActiveAt
        self.snippet = snippet
        self.isCurrentSpace = isCurrentSpace
        self.spaceTabCount = spaceTabCount
    }
}

/// Where an `AskMemoryItem` came from: a remembered page (with a text snippet) or plain history (title and URL
/// only, never page text).
public enum AskMemoryItemSource: Sendable, Equatable {
    case pageMemory
    case history
    /// One state of a page the person stayed on (`PageMemoryState`): its summary, labeled with when it was seen.
    case pageState
}

/// A candidate Ask can offer from the user's own data. Defined here, independent of PLAN-22 slice S1's page-memory
/// store, so S2 has no dependency on S1; S1 maps its `PageMemoryHit` to this when both land.
public struct AskMemoryItem: Sendable, Equatable {
    public let source: AskMemoryItemSource
    public let title: String
    public let host: String
    public let url: URL
    /// Text around the match. Always nil for `.history`: history holds only title and URL, never page text.
    public let snippet: String?
    public let date: Date
    /// For `.pageState`: when the state was last seen still true; `date` is when it was first seen.
    public let until: Date?

    public init(source: AskMemoryItemSource, title: String, host: String, url: URL, snippet: String?, date: Date,
                until: Date? = nil) {
        self.source = source
        self.title = title
        self.host = host
        self.url = url
        self.snippet = snippet
        self.date = date
        self.until = until
    }
}

/// Formats tool results. Every string that came from a website or a tab title goes through `UntrustedContent
/// .delimited`, so the whole formatted block is wrapped exactly once, with any markers the content itself tried to
/// inject already stripped.
public enum AskToolOutput {
    /// One group per space, under a line naming it and counting its tabs: the current space's first, then the
    /// others in the order they come. So "the tabs in this space" is never counted from another space's.
    public static func tabs(_ tabs: [AskTabSummary], ledger: inout AskLedger, now: Date) -> String {
        guard !tabs.isEmpty else { return "No open tabs." }
        var groups: [(current: Bool, name: String, tabs: [AskTabSummary])] = []
        for tab in tabs {
            if let index = groups.firstIndex(where: { $0.current == tab.isCurrentSpace && $0.name == tab.spaceName }) {
                groups[index].tabs.append(tab)
            } else {
                groups.append((tab.isCurrentSpace, tab.spaceName, [tab]))
            }
        }
        groups = groups.filter(\.current) + groups.filter { !$0.current }
        var lines: [String] = []
        for group in groups {
            let listed = group.tabs.count
            let total = max(listed, group.tabs.compactMap(\.spaceTabCount).max() ?? listed)
            let count = total > listed ? "\(listed) of \(total) open" : "\(listed) open"
            let name = field(group.name)
            lines.append(group.current ? "In this space (\(name)), \(count):" : "In \(name), \(count):")
            for tab in group.tabs {
                let id = ledger.issue(.tab(id: tab.tabID))
                let snippet = tab.snippet.map { "\t\(field($0, limit: maxSnippetLength))" } ?? ""
                lines.append("\(id)\t\(field(tab.title))\t\(field(tab.host))\t\(name)\t\(ageLabel(tab.lastActiveAt, now: now))\(snippet)")
            }
        }
        return UntrustedContent.delimited(lines.joined(separator: "\n"))
    }

    /// A page state's line says when it was seen ("Seen 14:05 — …"), so "the cheapest price I saw this morning" can
    /// be answered from the states of one page.
    public static func memory(_ items: [AskMemoryItem], ledger: inout AskLedger, now: Date,
                              calendar: Calendar = .current) -> String {
        guard !items.isEmpty else { return "No matching pages." }
        let lines = items.map { item -> String in
            let id = ledger.issue(.page(url: item.url, title: item.title))
            let kind = switch item.source {
            case .history: "history"
            case .pageMemory: "page"
            case .pageState: "state"
            }
            var text = item.snippet
            if item.source == .pageState {
                let seen = seenLabel(from: item.date, until: item.until, now: now, calendar: calendar)
                // " — ", not ":": a time right before a colon doesn't read as a time (`AskGrounding`).
                text = text.map { "\(seen) — \($0)" } ?? seen
            }
            let snippet = text.map { "\t\(field($0, limit: maxSnippetLength))" } ?? ""
            return "\(id)\t\(kind)\t\(field(item.title))\t\(field(item.host))\t\(ageLabel(item.until ?? item.date, now: now))\(snippet)"
        }
        return UntrustedContent.delimited(lines.joined(separator: "\n"))
    }

    /// "Seen 14:05", "Seen 14:05–16:30", "Seen Nov 29, 14:05" (another day), "Seen Nov 29, 14:05 to today 09:10", on
    /// a 24-hour clock.
    static func seenLabel(from start: Date, until end: Date?, now: Date, calendar: Calendar) -> String {
        func time(_ date: Date) -> String {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        func day(_ date: Date) -> String {
            guard !calendar.isDate(date, inSameDayAs: now) else { return "" }
            let parts = calendar.dateComponents([.month, .day], from: date)
            let month = months[max(0, min(11, (parts.month ?? 1) - 1))]
            return "\(month) \(parts.day ?? 1), "
        }
        var label = "Seen \(day(start))\(time(start))"
        if let end, end.timeIntervalSince(start) >= 60 {
            label += calendar.isDate(start, inSameDayAs: end) ? "–\(time(end))" : " to \(day(end).isEmpty ? "today " : day(end))\(time(end))"
        }
        return label
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// Shown (and told to the model) whenever page memory is off: Ask still works, over open tabs and history.
    public static let memoryOff = "Page memory is off. Using open tabs and history."

    /// What `readActivePage` says when the question isn't about the tab the person is looking at.
    public static let notAboutActivePage = "The question isn't about the tab the person is looking at. Answer from "
        + "the snippets, or search the pages."

    public static func page(title: String, host: String, text: String) -> String {
        UntrustedContent.delimited("\(field(title))\t\(field(host))\n\(text)")
    }

    /// One tab-separated field: tabs, line breaks and other control characters in a title, host or snippet become
    /// spaces, so a page can't forge extra columns or rows (an id line of its own) in the listing.
    static func field(_ text: String, limit: Int = maxFieldLength) -> String {
        let breaks = CharacterSet.controlCharacters.union(.newlines)
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { breaks.contains($0) ? " " : $0 }))
        // One page's title can be thousands of characters; uncapped, it would overflow every prompt it matches.
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    static let maxFieldLength = 200
    /// A snippet is what a question is answered from, so it gets more room than a title: a check-in time or a
    /// price sits in the sentence around the match, not in its first words. About 100 tokens; the callers' token
    /// budgets (`AskToolContext.fitting`) still decide how many entries a prompt holds.
    static let maxSnippetLength = 400

    private static func ageLabel(_ date: Date?, now: Date) -> String {
        guard let date else { return "" }
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3_600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3_600))h ago"
        default: return "\(Int(seconds / 86_400))d ago"
        }
    }
}

// MARK: - Carried-over turns

/// The earlier turns a new session of the same conversation starts with, so a follow-up still reads as one after
/// the session had to be replaced: a failed turn, a restart to make room or for the language check, a command-bar
/// question in between. Each turn is replayed as its question, with the ids of the tabs and pages it named so "open
/// it" still resolves, and its answer. Only turns with something to carry (an error or a stopped turn has none),
/// the last `maxTurns`, each answer cut to `maxAnswerLength`: the carried turns stay a small, fixed share of the
/// window, never instructions.
public enum AskCarryOver {
    public struct Turn: Sendable, Equatable {
        public let question: String
        public let answer: String
        /// The title of what the turn opened, if anything.
        public let opened: String?
        /// The tabs and pages the turn opened or named, by the ids the conversation's ledger issued.
        public let named: [Named]

        public init(question: String, answer: String, opened: String? = nil, named: [Named] = []) {
            self.question = question
            self.answer = answer
            self.opened = opened
            self.named = named
        }
    }

    public struct Named: Sendable, Equatable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public static let maxTurns = 3
    public static let maxAnswerLength = 200
    static let maxNamed = 4
    static let maxTitleLength = 80

    /// `turns`, oldest first, as a new session replays them: each one's prompt and response.
    public static func replay(_ turns: [Turn]) -> [(prompt: String, response: String)] {
        carried(turns).map { turn, response in
            let context = turn.named.isEmpty ? [] : ["\(namedLead)\n\(UntrustedContent.delimited(named(turn)))"]
            return (AskAnswerText.prompt(context: context, question: turn.question), response)
        }
    }

    /// The turns the session didn't answer itself (a clear match, a tab or history listing), for the next prompt's
    /// context, so "what are its ingredients?" after "which tab has the recipe?" knows what "its" is. Nil for none.
    public static func context(_ turns: [Turn]) -> String? {
        let blocks = carried(turns).map { turn, response in
            (["Q: \(turn.question)", "A: \(response)"] + (turn.named.isEmpty ? [] : [named(turn)]))
                .joined(separator: "\n")
        }
        guard !blocks.isEmpty else { return nil }
        return "\(earlierLead)\n\(UntrustedContent.delimited(blocks.joined(separator: "\n")))"
    }

    /// A question about something an earlier turn named: "what are its ingredients?", "open it".
    public static func refersBack(_ question: String) -> Bool {
        AskClearMatch.words(question).contains(where: backReferences.contains)
    }

    static let backReferences: Set<String> = ["it", "its", "itself", "them", "they", "their"]

    /// What "it" is: the first tab or page the latest turn that named any named.
    public static func referent(in turns: [Turn]) -> Named? {
        turns.last { !$0.named.isEmpty }?.named.first
    }

    /// The prompt line saying what "it" is, by its id.
    public static func referentLine(_ referent: Named) -> String {
        "\(referentLead) \(referent.id)."
    }

    static let referentLead = "In the question, “it” is"

    /// The last `maxTurns` turns with something to carry, each with its response cut to `maxAnswerLength`.
    private static func carried(_ turns: [Turn]) -> [(turn: Turn, response: String)] {
        let carried = turns.compactMap { turn -> (turn: Turn, response: String)? in
            let answer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let response = answer.isEmpty ? turn.opened.map({ "Opened \(AskAnswerText.quoted($0))." }) : answer
            else { return nil }
            return (turn, response.count > maxAnswerLength ? String(response.prefix(maxAnswerLength - 1)) + "…" : response)
        }
        return Array(carried.suffix(maxTurns))
    }

    /// One line per tab or page the turn named: its id, then its title.
    private static func named(_ turn: Turn) -> String {
        turn.named.prefix(maxNamed).map { "\($0.id)\t\(AskToolOutput.field($0.title, limit: maxTitleLength))" }
            .joined(separator: "\n")
    }

    static let namedLead = "Tabs and pages named:"
    static let earlierLead = "Earlier in this conversation:"
}
