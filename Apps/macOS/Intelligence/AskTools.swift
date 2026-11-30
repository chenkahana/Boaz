import BoazKit
import Foundation
import FoundationModels
import NaturalLanguage

/// What one Ask conversation can see and open: the space's profile's open tabs, its history and, when the user
/// turned it on, its page memory. Never Incognito, never another profile. `openTab` takes only ids `ledger` issued.
final class AskToolContext {
    weak var browser: BrowserState?
    let spaceID: String
    var ledger = AskLedger()
    /// What this turn opened, if anything.
    var opened: (title: String, target: AskTarget)?
    /// The session whose turn is running. Nil between turns, and as soon as a turn is cancelled or times out, so a
    /// tool call landing late (after Escape, a new question, closing the bar or panel, or the timeout) does nothing.
    var liveSession: UUID?
    /// Where this turn was asked. A panel turn never opens anything while the command bar is open.
    var surface: AskConversation.Surface = .panel
    /// Set while a turn is asked again after Apple Intelligence took its page text for an unsupported language:
    /// tabs and pages go to the model by title only.
    var withoutSnippets = false
    /// Whether this turn's question is about the tab the person is looking at (`AskClearMatch.isAbout`). Only then
    /// does `readActivePage` read it: another page's text, read for nothing, makes the model repeat it or fail.
    var asksAboutActivePage = true
    /// Every text this conversation's session was given (its prompts and tool results): an answer states only the
    /// times, prices and dates these hold (`AskGrounding`). Starts over with each new session.
    var heard: [String] = []

    init(browser: BrowserState, spaceID: String) {
        self.browser = browser
        self.spaceID = spaceID
    }

    var space: Space? { browser?.model.space(spaceID) }
    var memoryOn: Bool { PageMemoryCapture.shared.isEnabled }

    /// Checked on the main actor right before a tool acts; FoundationModels' own cancellation isn't relied on. A turn
    /// stops being live once the person moves on: the window shows another space, a switch to another profile's
    /// space is still waiting, or Ask stopped running here (AI turned off).
    func isLive(_ session: UUID) -> Bool {
        guard liveSession == session, !Task.isCancelled, let browser else { return false }
        return browser.spaceID == spaceID && !browser.awaitsProfileSwitch && browser.canAsk
    }

    /// Whether the window still shows a space of this conversation's profile; the window may have moved to another
    /// profile's space since the question was asked.
    private func showsOwnProfile(_ browser: BrowserState, _ space: Space) -> Bool {
        browser.currentSpace?.profileID == space.profileID
    }

    // MARK: Candidates

    /// The profile's tabs across its spaces: this space's first, each space's most recently used first.
    func profileTabs() -> [SidebarItem] {
        guard let browser, !browser.isIncognito, let space else { return [] }
        let model = browser.model
        let spaces = [space] + model.sidebar.spaces.filter { $0.id != space.id && $0.profileID == space.profileID }
        var seen = Set<String>()
        var result: [SidebarItem] = []
        func add(_ tabs: [SidebarItem]) {
            for tab in tabs where tab.kind == .tab && tab.url != nil && seen.insert(tab.id).inserted { result.append(tab) }
        }
        for space in spaces {
            add((model.allTodayTabs(in: space) + model.allPinnedTabs(in: space)).sorted(by: Self.recentFirst))
        }
        add(model.favorites(profileID: space.profileID))
        return result
    }

    /// Deterministic matches for `query`, no model: open tabs by their words, page memory by meaning, history by
    /// words. Each list is the profile's own; history and memory skip pages already open, and a remembered page
    /// that is open lends its snippet to its tab instead. The command bar's rows leave out the tab being looked at;
    /// the model's candidates (`includeActive`) keep it.
    func candidates(for query: String, limit: Int = 5, includeActive: Bool = false) async -> AskCandidates {
        let terms = PageMemoryRetrieval.terms(from: query)
        guard let browser, let space, !browser.isIncognito, !terms.isEmpty else { return AskCandidates() }
        let allTabs = profileTabs()
        let listable = includeActive ? allTabs : allTabs.filter { $0.id != browser.activeTabID }
        let profileID = space.profileID
        let memory = await PageMemoryCapture.shared.search(query, in: space, limit: limit)
            .filter { $0.page.profileID == profileID }
        // States of pages the person stayed on, even one still open: what it showed earlier is the point.
        let states = await PageMemoryCapture.shared.searchStates(query, in: space, limit: limit)
            .filter { $0.state.profileID == profileID }
        // An open hotel booking answers "the hotel's check-in time" from its remembered text.
        var snippets: [String: String] = [:]
        var remembered: [SidebarItem] = []
        for hit in memory {
            for tab in listable where snippets[tab.id] == nil && tab.url?.isSamePage(as: hit.page.url) == true {
                snippets[tab.id] = hit.snippet
                remembered.append(tab)
            }
        }
        var tabs = Self.rank(listable, terms: terms)
        tabs += remembered.filter { tab in !tabs.contains { $0.id == tab.id } }
        // History titles and addresses are offered even with page memory off (orchestrator decision, PLAN-22 review
        // M4), so "the tab I used to search flights to Milan" still works once that tab is closed. Never page text.
        let visits = (try? await browser.model.store?.historyCandidates(profileID: profileID, terms: terms)) ?? []
        var shown = allTabs.compactMap(\.url) + memory.map(\.page.url)
        var history: [HistoryVisit] = []
        for visit in visits where !shown.contains(where: { $0.isSamePage(as: visit.url) }) {
            history.append(visit)
            shown.append(visit.url)
            if history.count == limit { break }
        }
        return AskCandidates(tabs: Array(tabs.prefix(limit)), memory: memory.filter { hit in
            !allTabs.contains { $0.url?.isSamePage(as: hit.page.url) == true }
        }, history: history, states: states, snippets: snippets)
    }

    /// The command bar's rows for `query`: the tabs and the remembered and visited pages `candidates` found, in one
    /// list best first (`AskClearMatch.rows`), without the ones that share no word with it.
    func rows(for query: String) async -> [AskRow] {
        let found = await candidates(for: query)
        let rows = found.tabs.map(AskRow.tab) + found.memory.map(AskRow.memory) + found.history.map(AskRow.history)
        return AskClearMatch.rows(for: query, among: rows.map(candidate)).map { rows[$0] }
    }

    private func candidate(_ row: AskRow) -> AskClearMatch.Candidate {
        switch row {
        case .tab(let tab):
            .init(title: tab.title ?? tab.url?.host() ?? "", place: place(of: tab), address: tab.url?.absoluteString ?? "")
        case .memory(let hit): .init(title: hit.page.title, place: .visited, address: hit.page.url.absoluteString)
        case .history(let visit):
            .init(title: visit.title ?? visit.url.absoluteString, place: .visited, address: visit.url.absoluteString)
        }
    }

    private func place(of tab: SidebarItem) -> AskClearMatch.Candidate.Place {
        tab.spaceID == spaceID ? .currentSpace : tab.spaceID == nil ? .favorites : .space(spaceName(of: tab))
    }

    /// Tabs whose title or address contains a term, best first: a title hit counts 3, an address hit 2.
    static func rank(_ tabs: [SidebarItem], terms: [String]) -> [SidebarItem] {
        guard !terms.isEmpty else { return [] }
        let scored = tabs.compactMap { tab -> (tab: SidebarItem, score: Int)? in
            let title = tab.title ?? "", address = tab.url?.absoluteString ?? ""
            let score = terms.reduce(0) { score, term in
                score + (title.localizedCaseInsensitiveContains(term) ? 3 : 0)
                    + (address.localizedCaseInsensitiveContains(term) ? 2 : 0)
            }
            return score > 0 ? (tab, score) : nil
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : recentFirst($0.tab, $1.tab) }.map(\.tab)
    }

    private static func recentFirst(_ a: SidebarItem, _ b: SidebarItem) -> Bool {
        (a.lastActiveAt ?? .distantPast) > (b.lastActiveAt ?? .distantPast)
    }

    /// Whether `question` is about the tab the person is looking at: the tab "it" stands for, when the question
    /// says "it" (`referent`), else the one its words point to.
    func asksAboutActivePage(_ question: String, referent: String?) -> Bool {
        guard let tab = browser?.activeTab else { return false }
        if let referent { return ledger.resolve(referent) == .tab(id: tab.id) }
        return AskClearMatch.isAbout(question, title: tab.title ?? tab.url?.host() ?? "")
    }

    /// `found` with what `id` names first, a tab with its remembered passage for `question`: "what are its
    /// ingredients?" reads the recipe the last answer named, not the tab being looked at.
    func focusing(_ found: AskCandidates, on id: String, question: String) async -> AskCandidates {
        var found = found
        switch ledger.resolve(id) {
        case .tab(let tabID)?:
            guard let tab = profileTabs().first(where: { $0.id == tabID }) else { break }
            found.tabs = [tab] + found.tabs.filter { $0.id != tabID }
            if let url = tab.url, let passage = await PageMemoryCapture.shared.passage(of: url, in: space, query: question) {
                found.snippets[tabID] = passage
            }
        case .page(let url, _)?:
            if let index = found.memory.firstIndex(where: { $0.page.url.isSamePage(as: url) }) {
                found.memory.insert(found.memory.remove(at: index), at: 0)
            }
        case nil: break
        }
        return found
    }

    // MARK: Formatting

    /// Grouped by space, this space's first, each group counting all of its space's open tabs.
    func tabsOutput(_ tabs: [SidebarItem], snippets: [String: String] = [:]) -> String {
        let counts = Dictionary(grouping: profileTabs()) { $0.spaceID ?? "" }.mapValues(\.count)
        let summaries = tabs.map { tab in
            AskTabSummary(tabID: tab.id, title: tab.title ?? tab.url?.host() ?? "", host: tab.url?.host() ?? "",
                          spaceName: spaceName(of: tab), lastActiveAt: tab.lastActiveAt,
                          snippet: snippets[tab.id].flatMap(readable), isCurrentSpace: tab.spaceID == spaceID,
                          spaceTabCount: counts[tab.spaceID ?? ""])
        }
        return AskToolOutput.tabs(summaries, ledger: &ledger, now: .now)
    }

    private func spaceName(of tab: SidebarItem) -> String {
        tab.spaceID.flatMap { browser?.model.space($0)?.title } ?? "Favorites"
    }

    /// Pages this conversation listed that were read on the iPhone (`PageMemory.sourceDeviceID`), for the chips.
    private(set) var readOnIPhone: Set<URL> = []

    /// Whether `id` names a page read on the iPhone.
    func isReadOnIPhone(_ id: String) -> Bool {
        if case .page(let url, _) = ledger.resolve(id) { return readOnIPhone.contains(url) }
        return false
    }

    func pagesOutput(memory: [PageMemoryHit], history: [HistoryVisit], states: [PageStateHit] = []) -> String {
        let pages = memory.map { hit in
            // The summary says what the page is; the matched passage keeps the fact asked about (a check-in time), so
            // it comes first: a listing field holds 400 characters, and a summary first would push the passage out.
            // A page read on the iPhone holds only its summary, so that's all it has to say. Only iPhones sync
            // summaries, so any other device is one.
            let fromIPhone = hit.page.sourceDeviceID != nil
            if fromIPhone { readOnIPhone.insert(hit.page.url) }
            let passage = fromIPhone ? nil : readable(hit.snippet)
            let parts = [fromIPhone ? "read on your iPhone" : nil, passage, hit.page.summary.flatMap(readable)]
                .compactMap { $0 }
            return AskMemoryItem(source: .pageMemory, title: hit.page.title, host: hit.page.host, url: hit.page.url,
                                 snippet: parts.isEmpty ? nil : parts.joined(separator: " … "),
                                 date: hit.page.lastVisitedAt)
        }
        let visits = history.map { visit in
            AskMemoryItem(source: .history, title: visit.title ?? visit.url.absoluteString,
                          host: visit.url.host() ?? "", url: visit.url, snippet: nil, date: visit.visitedAt)
        }
        // Each state's summary, labeled with when it was seen ("Seen 14:05 — …").
        let seen = states.map { hit in
            AskMemoryItem(source: .pageState, title: hit.state.title, host: hit.state.host, url: hit.state.url,
                          snippet: readable(hit.state.summary), date: hit.state.capturedAt,
                          until: hit.state.lastSeenAt)
        }
        return AskToolOutput.memory(pages + seen + visits, ledger: &ledger, now: .now)
    }

    /// `snippet`, unless this turn goes without snippets or Apple Intelligence doesn't read its language: one
    /// page's Hebrew text would fail the whole question with "doesn't support this language".
    private func readable(_ snippet: String) -> String? {
        guard !withoutSnippets else { return nil }
        return AskLanguage.isReadable(snippet) ? snippet : nil
    }

    /// Every space of the profile with its open tabs, this space first, as `AskTabListing` answers "what tabs do I
    /// have open"; the chips are this space's tabs. Favorites, other profiles and Incognito stay out (`profileTabs`).
    func tabListing() -> (answer: String, chips: [(id: String, title: String)]) {
        var spaces: [(id: String, tabs: [SidebarItem])] = space.map { [($0.id, [])] } ?? []
        for tab in profileTabs() {
            guard let id = tab.spaceID else { continue }
            if let index = spaces.firstIndex(where: { $0.id == id }) { spaces[index].tabs.append(tab) }
            else { spaces.append((id, [tab])) }
        }
        let title = { (tab: SidebarItem) in tab.title ?? tab.url?.host() ?? "Tab" }
        let answer = AskTabListing.answer(spaces.map { space in
            AskTabListing.Space(name: browser?.model.space(space.id)?.title ?? "", isCurrent: space.id == spaceID,
                                titles: space.tabs.map(title))
        })
        let here = spaces.first { $0.id == spaceID }?.tabs ?? []
        let chips = here.prefix(4).map { (id: ledger.issue(.tab(id: $0.id)), title: title($0)) }
        return (answer, chips)
    }

    /// "Which tabs did I close": the profile's history for `period`, newest first, minus whatever is open in the
    /// profile now (`profileTabs`). Chips, like `tabListing`'s, open through the same `.page` path. Never Incognito.
    func historyListing(period: AskHistoryListing.Period) async -> (answer: String, chips: [(id: String, title: String)]) {
        guard let browser, !browser.isIncognito, let space else { return (AskHistoryListing.answer([], period: period), []) }
        let (since, until) = AskHistoryListing.range(for: period)
        let open = profileTabs().compactMap(\.url)
        let visits = (try? await browser.model.store?.recentHistory(profileID: space.profileID, since: since, until: until))
            ?? []
        let closed = visits.filter { visit in !open.contains { $0.isSamePage(as: visit.url) } }
        let title = { (visit: HistoryVisit) in visit.title?.isEmpty == false ? visit.title! : (visit.url.host() ?? visit.url.absoluteString) }
        let answer = AskHistoryListing.answer(closed.map(title), period: period)
        let chips = closed.prefix(4).map { visit in (id: ledger.issue(.page(url: visit.url, title: title(visit))), title: title(visit)) }
        return (answer, chips)
    }

    /// The one tab or page whose title settles `question` (`AskClearMatch`), with its id and the answer naming it.
    func clearMatch(for question: String, in found: AskCandidates, allWords: Bool = false)
        -> (id: String, title: String, answer: String)? {
        var targets: [(target: AskTarget, candidate: AskClearMatch.Candidate)] = profileTabs().map { tab in
            (.tab(id: tab.id), AskClearMatch.Candidate(title: tab.title ?? tab.url?.host() ?? "", place: place(of: tab)))
        }
        targets += found.memory.map { (.page(url: $0.page.url, title: $0.page.title), .init(title: $0.page.title, place: .visited)) }
        targets += found.history.map { visit in
            let title = visit.title ?? visit.url.absoluteString
            return (.page(url: visit.url, title: title), .init(title: title, place: .visited))
        }
        guard let index = AskClearMatch.winner(for: question, among: targets.map(\.candidate), allWords: allWords)
        else { return nil }
        let match = targets[index]
        return (ledger.issue(match.target), match.candidate.title, AskClearMatch.answer(for: match.candidate))
    }

    /// Opens what this conversation listed under `id`, for a described tab with a clear match (no model), as
    /// `openTab` would: never from the panel while the command bar is open. Its title, or nil when nothing opened.
    func openMatch(id: String) -> String? {
        guard surface == .commandBar || browser?.commandMode == nil, let target = ledger.resolve(id),
              case .opened(let title) = show(target) else { return nil }
        opened = (title, target)
        return title
    }

    /// The ledger ids of `found`'s entries, as `tabsOutput` and `pagesOutput` issued them, best first.
    func ids(of found: AskCandidates) -> [String] {
        found.tabs.map { ledger.issue(.tab(id: $0.id)) }
            + found.memory.map { ledger.issue(.page(url: $0.page.url, title: $0.page.title)) }
            + found.states.map { ledger.issue(.page(url: $0.state.url, title: $0.state.title)) }
            + found.history.map { ledger.issue(.page(url: $0.url, title: $0.title ?? $0.url.absoluteString)) }
    }

    /// The id of the tab the person is looking at, when `listing` (a `tabsOutput` of `tabs`) kept it.
    func activeTabID(in listing: String, of tabs: [SidebarItem]) -> String? {
        guard let tabID = browser?.activeTabID, tabs.contains(where: { $0.id == tabID }) else { return nil }
        let id = ledger.issue(.tab(id: tabID))
        return listing.contains("\n\(id)\t") ? id : nil
    }

    /// The longest listing of at most `count` entries that fits in `tokens`; halving keeps every block closed.
    static func fitting(_ count: Int, tokens: Int, _ make: (Int) -> String) async -> String {
        var count = count
        while true {
            let text = make(count)
            guard count > 1, await AIFeatures.fit(text, tokens: tokens).truncated else { return text }
            count /= 2
        }
    }

    // MARK: Tools

    /// Every open tab of the profile, the ones matching `query`'s words first: the model judges "a recipe" or "about
    /// work" by the titles, which a word match alone would miss.
    func listTabs(matching query: String) async -> String {
        let ranked = Self.matchesFirst(profileTabs(), terms: PageMemoryRetrieval.terms(from: query))
        // This space's tabs first, so a long listing that gets cut keeps them.
        let tabs = ranked.filter { $0.spaceID == spaceID } + ranked.filter { $0.spaceID != spaceID }
        return record(await Self.fitting(min(tabs.count, 30), tokens: AIFeatures.contextSize / 5) {
            tabsOutput(Array(tabs.prefix($0)))
        })
    }

    /// `tabs` ranked by `terms`, then the rest in their order.
    static func matchesFirst(_ tabs: [SidebarItem], terms: [String]) -> [SidebarItem] {
        let ranked = rank(tabs, terms: terms)
        return ranked + tabs.filter { tab in !ranked.contains { $0.id == tab.id } }
    }

    /// Remembered and visited pages, and the open tabs whose remembered text matches, with their snippets.
    func searchMemory(_ query: String) async -> String {
        let found = await candidates(for: query, includeActive: true)
        var parts = memoryOn ? [] : [AskToolOutput.memoryOff]
        let open = found.tabs.filter { found.snippets[$0.id] != nil }
        if !open.isEmpty {
            let tabs = await Self.fitting(open.count, tokens: AIFeatures.contextSize / 10) {
                tabsOutput(Array(open.prefix($0)), snippets: found.snippets)
            }
            parts.append("Open tabs with matching text:\n\(tabs)")
        }
        parts.append(await Self.fitting(found.pageCount, tokens: AIFeatures.contextSize / 5) {
            pagesOutput(memory: Array(found.memory.prefix($0)), history: Array(found.history.prefix($0)),
                        states: Array(found.states.prefix($0)))
        })
        return record(parts.joined(separator: "\n"))
    }

    func readActivePage() async -> String {
        let unreadable = "The active tab can't be read."
        guard asksAboutActivePage else { return AskToolOutput.notAboutActivePage }
        #if BOAZ_CHROMIUM
        // Only the conversation's own profile's page, even when the window moved to another profile's space.
        guard let browser, !browser.isIncognito, let space, showsOwnProfile(browser, space),
              let tab = browser.activeTab, !browser.isPrivate(tab), tab.profileID == space.profileID,
              let engine = try? browser.enginePage(for: tab),
              let page = engine.adapter as? ChromiumEnginePageAdapter, !page.profile.isPrivate,
              let text = try? await PageText.extractThrowing(from: page) else { return unreadable }
        let fitted = await AIFeatures.fit(text.text, tokens: AIFeatures.contextSize / 3)
        return record(AskToolOutput.page(title: text.title, host: text.host, text: fitted.text))
        #else
        return unreadable
        #endif
    }

    private func record(_ output: String) -> String {
        heard.append(output)
        return output
    }

    func openTab(id: String, session: UUID) -> String {
        // The command bar the person opened since the question stays open.
        guard isLive(session), surface == .commandBar || browser?.commandMode == nil else { return AskTools.notLive }
        guard let target = ledger.resolve(id) else { return "No tab or page has that id." }
        guard ledger.claimOpen() else { return "A tab was already opened." }
        switch show(target) {
        case .opened(let title):
            opened = (title, target)
            return "Opened \(id)."
        case .failed(let reason):
            return reason
        }
    }

    /// A chip in the chat panel: opens what this conversation listed under `id`, as `openTab` does. Ids only.
    func reopen(id: String) {
        guard let target = ledger.resolve(id) else { return }
        _ = show(target)
    }

    /// The title `id` was listed with, while this conversation's ledger holds it.
    func title(of id: String) -> String? {
        switch ledger.resolve(id) {
        case .tab(let tabID): browser?.tab(tabID).map { $0.title ?? $0.url?.host() ?? "Tab" }
        case .page(let url, let title): title.isEmpty ? url.host() ?? url.absoluteString : title
        case nil: nil
        }
    }

    private enum Shown { case opened(String), failed(String) }

    private func show(_ target: AskTarget) -> Shown {
        guard let browser, !browser.isIncognito, let space else { return .failed("Nothing was opened.") }
        switch target {
        case .tab(let tabID):
            guard let tab = browser.tab(tabID), profileTabs().contains(where: { $0.id == tabID }) else {
                return .failed("That tab is closed.")
            }
            let title = tab.title ?? tab.url?.host() ?? "Tab"
            browser.model.reveal(tab)
            browser.activate(tab)
            browser.model.showToast("Opened “\(title)”")
            return .opened(title)
        case .page(let url, let title):
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return .failed("That page can't be opened.")
            }
            // Opened again since it was listed (an earlier turn opened it): switch to that tab, no second copy.
            if let tab = profileTabs().first(where: { $0.url?.isSamePage(as: url) == true }) {
                return show(.tab(id: tab.id))
            }
            let name = title.isEmpty ? url.host() ?? url.absoluteString : title
            if showsOwnProfile(browser, space) {
                // In the current space, whichever of the profile's spaces the page was read in.
                browser.openTab(url, below: browser.newTabAnchor, routing: .none)
            } else {
                // The window moved to another profile's space: open in the conversation's own space and switch to
                // it, never in the other profile's session (must-have #3).
                guard let tab = browser.model.newTab(url, title: title.isEmpty ? nil : title, in: space.id) else {
                    return .failed("Nothing was opened.")
                }
                browser.activate(tab)
            }
            browser.commandMode = nil
            browser.model.showToast("Opened “\(name)”")
            return .opened(name)
        }
    }
}

/// One of the command bar's rows while asking.
enum AskRow {
    case tab(SidebarItem)
    case memory(PageMemoryHit)
    case history(HistoryVisit)
}

/// The deterministic matches the command bar shows while asking, and the model reads first.
struct AskCandidates {
    var tabs: [SidebarItem] = []
    var memory: [PageMemoryHit] = []
    var history: [HistoryVisit] = []
    /// States of pages the person stayed on, best first; they open as their page.
    var states: [PageStateHit] = []
    /// Remembered text of open tabs whose page memory matched, by tab id.
    var snippets: [String: String] = [:]
    var isEmpty: Bool { tabs.isEmpty && memory.isEmpty && history.isEmpty && states.isEmpty }
    /// The longest of the page lists, which `AskToolContext.fitting` halves together.
    var pageCount: Int { max(memory.count, history.count, states.count) }
}

enum AskTools {
    /// Exhaustive switch over `registry.names`; there is no other way to build a tool for a session.
    /// `session` is the token `AskToolContext.liveSession` holds while this session's turn runs.
    static func make(_ registry: AskToolRegistry, context: AskToolContext, session: UUID) -> [any Tool] {
        registry.names.map { name -> any Tool in
            switch name {
            case .searchBrowsingMemory: SearchBrowsingMemoryTool(context: context, session: session)
            case .readActivePage: ReadActivePageTool(context: context, session: session)
            case .listTabs: ListTabsTool(context: context, session: session)
            case .openTab: OpenTabTool(context: context, session: session)
            }
        }
    }

    nonisolated static let notAllowed = "That tool isn't available."
    nonisolated static let notLive = "The person stopped this question. Nothing was done."
}

nonisolated struct SearchBrowsingMemoryTool: Tool {
    @Generable
    struct Arguments {
        @Guide(description: "Words to look for in the titles, addresses and text of pages the person visited")
        var query: String
    }

    let context: AskToolContext
    let session: UUID
    let name = AskToolName.searchBrowsingMemory.rawValue
    let description = "Finds pages the person visited before, from their history and remembered pages. Returns ids like P1."

    @concurrent func call(arguments: Arguments) async throws -> String {
        guard AskToolRegistry.standard.allows(name) else { return AskTools.notAllowed }
        guard await context.isLive(session) else { return AskTools.notLive }
        return await context.searchMemory(arguments.query)
    }
}

nonisolated struct ListTabsTool: Tool {
    @Generable
    struct Arguments {
        @Guide(description: "Words to look for in tab titles and addresses, or empty to list every open tab")
        var query: String
    }

    let context: AskToolContext
    let session: UUID
    let name = AskToolName.listTabs.rawValue
    let description = "Lists the person's open tabs, best matches first. Returns ids like T1."

    @concurrent func call(arguments: Arguments) async throws -> String {
        guard AskToolRegistry.standard.allows(name) else { return AskTools.notAllowed }
        guard await context.isLive(session) else { return AskTools.notLive }
        return await context.listTabs(matching: arguments.query)
    }
}

nonisolated struct ReadActivePageTool: Tool {
    @Generable
    struct Arguments {
        @Guide(description: "What to look for on the page")
        var focus: String
    }

    let context: AskToolContext
    let session: UUID
    let name = AskToolName.readActivePage.rawValue
    let description = "Reads the text of the tab the person is looking at."

    @concurrent func call(arguments: Arguments) async throws -> String {
        guard AskToolRegistry.standard.allows(name) else { return AskTools.notAllowed }
        guard await context.isLive(session) else { return AskTools.notLive }
        return await context.readActivePage()
    }
}

nonisolated struct OpenTabTool: Tool {
    @Generable
    struct Arguments {
        @Guide(description: "An id from listTabs or searchBrowsingMemory, like T2 or P5")
        var id: String
    }

    let context: AskToolContext
    let session: UUID
    let name = AskToolName.openTab.rawValue
    let description = "Opens one tab or page the person asked for, by its id. Only ids from the candidates or tool results work."

    @concurrent func call(arguments: Arguments) async throws -> String {
        guard AskToolRegistry.standard.allows(name) else { return AskTools.notAllowed }
        return await context.openTab(id: arguments.id, session: session)
    }
}

/// Whether Apple Intelligence reads a text's language.
enum AskLanguage {
    /// Text whose language can't be told counts as readable.
    static func isReadable(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return true }
        return SystemLanguageModel.default.supportsLocale(Locale(identifier: language.rawValue))
    }
}
