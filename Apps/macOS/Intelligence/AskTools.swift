import BoazKit
import Foundation
import FoundationModels
import NaturalLanguage

/// What one Ask conversation can see and open: the open tabs of every space and profile on this Mac and the tabs the
/// other devices sync, the history of every profile and, when the user turned it on, page memory with the pages read
/// on the other devices. Never Incognito. Every result says its device and space (`AskOrigin`), and opens in its own
/// profile (`show`). `openTab` takes only ids `ledger` issued.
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
    /// The turn asks a question (`AskClearMatch.isQuestion`) in the panel: `openTab` opens nothing, as on the iPhone.
    var answersOnly = false
    /// Whether this turn's question is about the tab the person is looking at (`AskClearMatch.isAbout`). Only then
    /// does `readActivePage` read it: another page's text, read for nothing, makes the model repeat it or fail.
    var asksAboutActivePage = true
    /// Selection at submission and the URL-bound evidence actually returned in this model attempt.
    var submittedPage: (tabID: String, url: URL)?
    var activePageRead: (id: String, text: String)?
    /// Every text this conversation's session was given (its prompts and tool results): an answer states only the
    /// times, prices and dates these hold (`AskGrounding`). Starts over with each new session.
    var heard: [String] = []
    /// The page each listed tab showed when it was listed, by tab id.
    private var listed: [String: (target: AskTarget, title: String)] = [:]
    /// The tabs listed with more than one page: an answer can't tell which of them it came from.
    private var relisted: Set<String> = []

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

    /// Every open tab Ask knows, never Incognito: this space's first, then this Mac's other spaces of every profile
    /// in sidebar order, each space's most recently used first; then every profile's favorites, this one's first;
    /// then the tabs the other devices sync (an iPhone's tabs, another Mac's Today).
    func openTabs() -> [SidebarItem] {
        guard let browser, !browser.isIncognito, let space else { return [] }
        let model = browser.model
        let spaces = [space] + model.sidebar.spaces.filter { $0.id != space.id }
        var seen = Set<String>()
        var result: [SidebarItem] = []
        func add(_ tabs: [SidebarItem]) {
            for tab in tabs where tab.kind == .tab && tab.url != nil && tab.profileID != PageMemoryPolicy.privateProfileID
                && seen.insert(tab.id).inserted { result.append(tab) }
        }
        for space in spaces {
            add((model.allTodayTabs(in: space) + model.allPinnedTabs(in: space)).sorted(by: Self.recentFirst))
        }
        for profile in [space.profileID] + model.sidebar.profiles.map(\.id).filter({ $0 != space.profileID }) {
            add(model.favorites(profileID: profile))
        }
        for device in model.otherDevices {
            switch device.platform {
            case .iOS: add(model.sidebar.mobileTabs(onDevice: device.id))
            case .macOS:
                for space in spaces {
                    add(model.sidebar.clearable(in: space.id, onDevice: device.id).tabs.sorted(by: Self.recentFirst))
                }
            }
        }
        return result
    }

    /// Whether `tab` is in this Mac's sidebar: a pinned tab or favorite, or a Today tab of this Mac's.
    private func isOnThisMac(_ tab: SidebarItem) -> Bool {
        tab.deviceID == nil || tab.deviceID == browser?.model.deviceID
    }

    /// Deterministic matches for `query`, no model: open tabs by their words, page memory by meaning, history by
    /// words, each across every profile. History and memory skip pages already open in their profile, and a
    /// remembered page that is open lends its snippet to its tab instead. The command bar's rows leave out the tab
    /// being looked at; the model's candidates (`includeActive`) keep it.
    func candidates(for query: String, limit: Int = 5, includeActive: Bool = false) async -> AskCandidates {
        let terms = PageMemoryRetrieval.terms(from: query)
        guard let browser, let space, !browser.isIncognito, !terms.isEmpty else { return AskCandidates() }
        let allTabs = openTabs()
        let listable = includeActive ? allTabs : allTabs.filter { $0.id != browser.activeTabID }
        let memory = await PageMemoryCapture.shared.search(query, in: space, limit: limit, everyProfile: true)
        // States of pages the person stayed on, even one still open: what it showed earlier is the point.
        let states = await PageMemoryCapture.shared.searchStates(query, limit: limit)
        // An open hotel booking answers "the hotel's check-in time" from its remembered text.
        var snippets: [String: String] = [:]
        var remembered: [SidebarItem] = []
        for hit in memory {
            for tab in listable where snippets[tab.id] == nil && Self.shows(tab, hit.page.url, of: hit.page.profileID) {
                snippets[tab.id] = hit.snippet
                remembered.append(tab)
            }
        }
        var tabs = Self.rank(listable, terms: terms)
        tabs += remembered.filter { tab in !tabs.contains { $0.id == tab.id } }
        // History titles and addresses are offered even with page memory off (orchestrator decision, PLAN-22 review
        // M4), so "the tab I used to search flights to Milan" still works once that tab is closed. Never page text.
        let cutoff = Date.now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400)
        let visits = (try? await browser.model.store?.historyCandidates(profileID: nil, terms: terms,
                                                                        since: cutoff)) ?? []
        var shown: [(url: URL?, profileID: String)] = allTabs.map { ($0.url, $0.profileID) }
            + memory.map { ($0.page.url, $0.page.profileID) }
        var history: [HistoryVisit] = []
        for visit in visits where !shown.contains(where: {
            $0.profileID == visit.profileID && $0.url?.isSamePage(as: visit.url) == true
        }) {
            history.append(visit)
            shown.append((visit.url, visit.profileID))
            if history.count == limit { break }
        }
        return AskCandidates(tabs: Array(tabs.prefix(limit)), memory: memory.filter { hit in
            !allTabs.contains { Self.shows($0, hit.page.url, of: hit.page.profileID) }
        }, history: history, states: states, snippets: snippets)
    }

    /// Whether `tab` shows the page at `url` of `profileID`.
    private static func shows(_ tab: SidebarItem, _ url: URL, of profileID: String) -> Bool {
        tab.profileID == profileID && tab.url?.isSamePage(as: url) == true
    }

    /// The command bar's rows for `query`: the tabs and the remembered and visited pages `candidates` found, in one
    /// list best first (`AskClearMatch.rows`), without the ones that share no word with it.
    func rows(for query: String) async -> [AskRow] {
        let found = await candidates(for: query)
        let rows = found.tabs.map(AskRow.tab) + found.memory.map(AskRow.memory) + found.history.map(AskRow.history)
        return AskClearMatch.rows(for: query, among: rows.map(candidate)).map { rows[$0] }
    }

    /// A command bar row's device and space ("this Mac · Work", "your iPhone").
    func place(of row: AskRow) -> String {
        switch row {
        case .tab(let tab): origin(of: tab).label
        case .memory(let hit): origin(of: hit).label
        case .history(let visit): origin(of: visit).label
        }
    }

    /// A command bar row picked while asking: it opens where `openTab` would open it (`show`).
    func open(_ row: AskRow) {
        switch row {
        case .tab(let tab): _ = show(.tab(id: tab.id))
        case .memory(let hit): _ = show(target(of: hit))
        case .history(let visit): _ = show(target(of: visit))
        }
    }

    private func candidate(_ row: AskRow) -> AskClearMatch.Candidate {
        switch row {
        case .tab(let tab):
            .init(title: tab.title ?? tab.url?.host() ?? "", place: place(of: tab), address: tab.url?.absoluteString ?? "",
                  origin: origin(of: tab))
        case .memory(let hit):
            .init(title: hit.page.title, place: .visited, address: hit.page.url.absoluteString, origin: origin(of: hit))
        case .history(let visit):
            .init(title: visit.title ?? visit.url.absoluteString, place: .visited, address: visit.url.absoluteString,
                  origin: origin(of: visit))
        }
    }

    private func place(of tab: SidebarItem) -> AskClearMatch.Candidate.Place {
        if tab.spaceID == spaceID { return .currentSpace }
        if tab.spaceID == nil, isOnThisMac(tab), tab.profileID == space?.profileID { return .favorites }
        return .space(spaceName(of: tab))
    }

    // MARK: Origins

    /// The device and space of each page this conversation listed, for its chips.
    private var origins: [AskTarget: AskOrigin] = [:]

    private func origin(device: String?, spaceID: String?, profileID: String) -> AskOrigin {
        guard let model = browser?.model else { return AskOrigin(device: AskOrigin.thisMac, space: nil) }
        return AskOrigin.of(deviceID: device, spaceID: spaceID, profileID: profileID, in: model.sidebar,
                            localDeviceID: model.deviceID)
    }

    /// A favorite's space is its profile's Favorites.
    private func origin(of tab: SidebarItem) -> AskOrigin {
        let origin = origin(device: tab.deviceID, spaceID: tab.spaceID, profileID: tab.profileID)
        guard tab.spaceID == nil, isOnThisMac(tab) else { return origin }
        return AskOrigin(device: origin.device, space: spaceName(of: tab))
    }

    private func origin(of hit: PageMemoryHit) -> AskOrigin {
        origin(device: hit.page.sourceDeviceID, spaceID: hit.page.spaceID, profileID: hit.page.profileID)
    }

    /// States stay on the device that made them.
    private func origin(of hit: PageStateHit) -> AskOrigin {
        origin(device: nil, spaceID: hit.state.spaceID, profileID: hit.state.profileID)
    }

    /// History stays on the device it was made on, and records no space.
    private func origin(of visit: HistoryVisit) -> AskOrigin {
        origin(device: nil, spaceID: nil, profileID: visit.profileID)
    }

    private func target(of hit: PageMemoryHit) -> AskTarget {
        .pageInProfile(url: hit.page.url, title: hit.page.title, profileID: hit.page.profileID)
    }

    private func target(of hit: PageStateHit) -> AskTarget {
        .pageInProfile(url: hit.state.url, title: hit.state.title, profileID: hit.state.profileID)
    }

    private func target(of visit: HistoryVisit) -> AskTarget {
        .pageInProfile(url: visit.url, title: visit.title ?? visit.url.absoluteString, profileID: visit.profileID)
    }

    /// `target`'s id, its origin kept for `place(of:)`.
    private func issue(_ target: AskTarget, from origin: AskOrigin) -> String {
        origins[target] = origin
        return ledger.issue(target)
    }

    /// The device and space of what `id` names, while this conversation's ledger holds it.
    func place(of id: String) -> String? {
        switch ledger.resolve(id) {
        case .tab(let tabID)?: openTabs().first { $0.id == tabID }.map { origin(of: $0).label }
        case let target?: origins[target]?.label
        case nil: nil
        }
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
        if let referent { return ids(ofSamePageAs: referent).contains(ledger.issue(.tab(id: tab.id))) }
        return AskClearMatch.isAbout(question, title: tab.title ?? tab.url?.host() ?? "")
    }

    /// `found` with what `id` names first, a tab with its remembered passage for `question`: "what are its
    /// ingredients?" reads the recipe the last answer named, not the tab being looked at.
    func focusing(_ found: AskCandidates, on id: String, question: String) async -> AskCandidates {
        var found = found
        switch ledger.resolve(id) {
        case .tab(let tabID)?:
            guard let tab = openTabs().first(where: { $0.id == tabID }) else { break }
            found.tabs = [tab] + found.tabs.filter { $0.id != tabID }
            if let url = tab.url,
               let passage = await PageMemoryCapture.shared.passage(of: url, profileID: tab.profileID, query: question) {
                found.snippets[tabID] = passage
            }
        case .page(let url, _)?, .pageInProfile(let url, _, _)?:
            if let index = found.memory.firstIndex(where: { $0.page.url.isSamePage(as: url) }) {
                found.memory.insert(found.memory.remove(at: index), at: 0)
            }
        case nil: break
        }
        return found
    }

    // MARK: Formatting

    /// Grouped by device and space, this space's first, each group counting all of its space's open tabs.
    func tabsOutput(_ tabs: [SidebarItem], snippets: [String: String] = [:]) -> String {
        let counts = Dictionary(grouping: openTabs()) { group(of: $0) }.mapValues(\.count)
        let summaries = tabs.map { tab in
            if let url = tab.url {
                let title = tab.title ?? url.host() ?? "Tab"
                if case .pageInProfile(let old, _, let profileID)? = listed[tab.id]?.target,
                   !Self.shows(tab, old, of: profileID) { relisted.insert(tab.id) }
                listed[tab.id] = (.pageInProfile(url: url, title: title, profileID: tab.profileID), title)
            }
            return AskTabSummary(tabID: tab.id, title: tab.title ?? tab.url?.host() ?? "", host: tab.url?.host() ?? "",
                          spaceName: spaceName(of: tab), lastActiveAt: tab.lastActiveAt,
                          snippet: snippets[tab.id].flatMap(readable), isCurrentSpace: tab.spaceID == spaceID,
                          spaceTabCount: counts[group(of: tab)], origin: origin(of: tab))
        }
        return AskToolOutput.tabs(summaries, ledger: &ledger, now: .now)
    }

    /// Which listing group a tab is in: its space on this Mac, its profile's favorites, or a device's space.
    private func group(of tab: SidebarItem) -> String {
        guard isOnThisMac(tab) else { return "\(tab.deviceID ?? "")/\(tab.spaceID ?? "")" }
        return tab.spaceID ?? "favorites/\(tab.profileID)"
    }

    /// A tab's space; a favorite's is its profile's Favorites, and an iPhone's tab has none.
    private func spaceName(of tab: SidebarItem) -> String {
        if let id = tab.spaceID { return browser?.model.space(id)?.title ?? "" }
        guard isOnThisMac(tab) else { return "" }
        guard tab.profileID != space?.profileID, let model = browser?.model,
              let profile = AskOrigin.profileName(tab.profileID, in: model.sidebar) else { return "Favorites" }
        return "\(profile) Favorites"
    }

    func pagesOutput(memory: [PageMemoryHit], history: [HistoryVisit], states: [PageStateHit] = []) -> String {
        let pages = memory.map { hit in
            // The summary says what the page is; the matched passage keeps the fact asked about (a check-in time), so
            // it comes first: a listing field holds 400 characters, and a summary first would push the passage out.
            // A page read on another device holds only its summary, so that's all it has to say.
            let elsewhere = hit.page.sourceDeviceID.map { $0 != browser?.model.deviceID } ?? false
            let passage = elsewhere ? nil : readable(hit.snippet)
            let parts = [passage, hit.page.summary.flatMap(readable)].compactMap { $0 }
            let origin = origin(of: hit)
            origins[target(of: hit)] = origin
            return AskMemoryItem(source: .pageMemory, title: hit.page.title, host: hit.page.host, url: hit.page.url,
                                 snippet: parts.isEmpty ? nil : parts.joined(separator: " … "),
                                 date: hit.page.lastVisitedAt, origin: origin, profileID: hit.page.profileID)
        }
        let visits = history.map { visit in
            let origin = origin(of: visit)
            origins[target(of: visit)] = origin
            return AskMemoryItem(source: .history, title: visit.title ?? visit.url.absoluteString,
                                 host: visit.url.host() ?? "", url: visit.url, snippet: nil, date: visit.visitedAt,
                                 origin: origin, profileID: visit.profileID)
        }
        // Each state's summary, labeled with when it was seen ("Seen 14:05 — …").
        let seen = states.map { hit in
            let origin = origin(of: hit)
            origins[target(of: hit)] = origin
            return AskMemoryItem(source: .pageState, title: hit.state.title, host: hit.state.host, url: hit.state.url,
                                 snippet: readable(hit.state.summary), date: hit.state.capturedAt,
                                 until: hit.state.lastSeenAt, origin: origin, profileID: hit.state.profileID)
        }
        return AskToolOutput.memory(pages + seen + visits, ledger: &ledger, now: .now)
    }

    /// `snippet`, unless this turn goes without snippets or Apple Intelligence doesn't read its language: one
    /// page's Hebrew text would fail the whole question with "doesn't support this language".
    private func readable(_ snippet: String) -> String? {
        guard !withoutSnippets else { return nil }
        return AskLanguage.isReadable(snippet) ? snippet : nil
    }

    /// Every space with its open tabs, this space first, then this Mac's other spaces of every profile, then each
    /// other device's, as `AskTabListing` answers "what tabs do I have open"; the chips are this space's tabs.
    /// Favorites and Incognito stay out (`openTabs`).
    func tabListing() -> (answer: String, chips: [(id: String, title: String)]) {
        var spaces: [(key: String, name: String, origin: AskOrigin?, tabs: [SidebarItem])] =
            space.map { [($0.id, $0.title, nil, [])] } ?? []
        for tab in openTabs() {
            let here = isOnThisMac(tab)
            guard tab.spaceID != nil || !here else { continue }
            let key = group(of: tab)
            if let index = spaces.firstIndex(where: { $0.key == key }) { spaces[index].tabs.append(tab) }
            else { spaces.append((key, spaceName(of: tab), here ? nil : origin(of: tab), [tab])) }
        }
        let title = { (tab: SidebarItem) in tab.title ?? tab.url?.host() ?? "Tab" }
        let answer = AskTabListing.answer(spaces.map { space in
            AskTabListing.Space(name: space.name, isCurrent: space.key == spaceID, titles: space.tabs.map(title),
                                origin: space.origin)
        })
        let here = spaces.first { $0.key == spaceID }?.tabs ?? []
        let chips = here.prefix(4).map { (id: ledger.issue(.tab(id: $0.id)), title: title($0)) }
        return (answer, chips)
    }

    /// "Which tabs did I close": every profile's history for `period`, newest first, minus whatever is open in its
    /// profile now (`openTabs`). Chips, like `tabListing`'s, open through the same page path. Never Incognito.
    func historyListing(period: AskHistoryListing.Period) async -> (answer: String, chips: [(id: String, title: String)]) {
        guard let browser, !browser.isIncognito, space != nil else { return (AskHistoryListing.answer([], period: period), []) }
        let (since, until) = AskHistoryListing.range(for: period)
        let open = openTabs()
        let cutoff = Date.now.addingTimeInterval(-Double(PageSummaryPolicy.retentionDays) * 86_400)
        let visits = (try? await browser.model.store?.recentHistory(profileID: nil, since: max(since ?? cutoff, cutoff),
                                                                    until: until)) ?? []
        let closed = visits.filter { visit in !open.contains { Self.shows($0, visit.url, of: visit.profileID) } }
        let title = { (visit: HistoryVisit) in visit.title?.isEmpty == false ? visit.title! : (visit.url.host() ?? visit.url.absoluteString) }
        let answer = AskHistoryListing.answer(closed.map(title), period: period)
        let chips = closed.prefix(4).map { visit in
            (id: issue(.pageInProfile(url: visit.url, title: title(visit), profileID: visit.profileID), from: origin(of: visit)),
             title: title(visit))
        }
        return (answer, chips)
    }

    /// The one tab or page whose title settles `question` (`AskClearMatch`), with its id and the answer naming it.
    func clearMatch(for question: String, in found: AskCandidates, allWords: Bool = false)
        -> (id: String, title: String, answer: String)? {
        var targets: [(target: AskTarget, candidate: AskClearMatch.Candidate)] = openTabs().map { tab in
            (.tab(id: tab.id), AskClearMatch.Candidate(title: tab.title ?? tab.url?.host() ?? "", place: place(of: tab),
                                                       origin: origin(of: tab)))
        }
        targets += found.memory.map { (target(of: $0), .init(title: $0.page.title, place: .visited, origin: origin(of: $0))) }
        targets += found.history.map { visit in
            (target(of: visit), .init(title: visit.title ?? visit.url.absoluteString, place: .visited, origin: origin(of: visit)))
        }
        guard let index = AskClearMatch.winner(for: question, among: targets.map(\.candidate), allWords: allWords)
        else { return nil }
        let match = targets[index]
        let id = match.candidate.origin.map { issue(match.target, from: $0) } ?? ledger.issue(match.target)
        return (id, match.candidate.title, AskClearMatch.answer(for: match.candidate))
    }

    /// Opens what this conversation listed under `id`, for a described tab with a clear match (no model), as
    /// `openTab` would: never from the panel while the command bar is open. Its title, or nil when nothing opened.
    func openMatch(id: String) -> String? {
        guard surface == .commandBar || browser?.commandMode == nil, let target = ledger.resolve(id),
              case .opened(let title) = show(target) else { return nil }
        opened = (title, target)
        return title
    }

    /// Every id this conversation issued for the page `id` names: its tab, and its page, state and history rows, at
    /// the same address in the same profile. `asListed` goes by the page a tab showed when it was listed, for what an
    /// answer was built from; a tab listed with more than one page is then no other id's page.
    func ids(ofSamePageAs id: String, asListed: Bool = false) -> Set<String> {
        let tabs = Dictionary(openTabs().map { ($0.id, $0) }) { first, _ in first }
        func address(_ target: AskTarget) -> (url: URL, profileID: String?)? {
            switch target {
            case .tab(let tabID):
                if asListed, relisted.contains(tabID) { return nil }
                if asListed, let page = listed[tabID]?.target { return address(page) }
                guard let tab = tabs[tabID], let url = tab.url else { return nil }
                return (url, tab.profileID)
            case .page(let url, _): return (url, space?.profileID)
            case .pageInProfile(let url, _, let profileID): return (url, profileID)
            }
        }
        guard let page = ledger.resolve(id).flatMap(address) else { return [id] }
        return ledger.ids { target in
            address(target).map { $0.url.isSamePage(as: page.url) && $0.profileID == page.profileID } ?? false
        }.union([id])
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

    /// Every open tab, the ones matching `query`'s words first: the model judges "a recipe" or "about work" by the
    /// titles, which a word match alone would miss.
    func listTabs(matching query: String) async -> String {
        let ranked = Self.matchesFirst(openTabs(), terms: PageMemoryRetrieval.terms(from: query))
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

    func readActivePage(session: UUID) async -> String {
        let unreadable = "The active tab can't be read."
        guard asksAboutActivePage else { return AskToolOutput.notAboutActivePage }
        // A title-only retry must not reintroduce the same site text or reuse an earlier attempt's evidence.
        guard !withoutSnippets, isLive(session) else { return unreadable }
        #if BOAZ_CHROMIUM
        guard let submittedPage, let browser, !browser.isIncognito, let space, showsOwnProfile(browser, space),
              let tab = browser.activeTab, tab.id == submittedPage.tabID, !browser.isPrivate(tab),
              tab.profileID == space.profileID, let engine = try? browser.enginePage(for: tab),
              let page = engine.adapter as? ChromiumEnginePageAdapter, !page.profile.isPrivate else { return unreadable }
        let original = page.state
        guard let url = original.url, url == submittedPage.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let text = try? await PageText.extractThrowing(from: page) else { return unreadable }
        let fitted = await AIFeatures.fit(text.text, tokens: AIFeatures.contextSize / 3)
        let delivered = fitted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !delivered.isEmpty, isLive(session), browser.activeTabID == tab.id,
              page.state.lifecycle == .active, page.state.navigationID == original.navigationID,
              page.state.url == url else { return unreadable }
        // A tab ID could later resolve to a different address. The source chip must keep this exact page and profile.
        let id = issue(.pageInProfile(url: url, title: text.title, profileID: tab.profileID), from: origin(of: tab))
        activePageRead = (id, delivered)
        return "Source: \(id)\n" + AskToolOutput.page(title: text.title, host: text.host, text: delivered)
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
        guard !answersOnly else { return "Not opened: this is a question. Answer it." }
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
    /// With `page`, the tab only while it still shows that page.
    func reopen(id: String, page: AskTarget? = nil) {
        guard var target = ledger.resolve(id) else { return }
        if case .tab(let tabID) = target, let page, case .pageInProfile(let url, _, let profileID) = page,
           !openTabs().contains(where: { $0.id == tabID && Self.shows($0, url, of: profileID) }) {
            target = page
        }
        _ = show(target)
    }

    /// The page the tab `id` showed when it was listed, when it's one a chip can open again.
    func listedPage(of id: String) -> (target: AskTarget, title: String)? {
        guard case .tab(let tabID)? = ledger.resolve(id), let page = listed[tabID],
              case .pageInProfile(let url, _, _) = page.target,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return page
    }

    /// Whether `id` was listed with more than one page.
    func isAmbiguous(_ id: String) -> Bool {
        guard case .tab(let tabID)? = ledger.resolve(id) else { return false }
        return relisted.contains(tabID)
    }

    /// New Chat: nothing listed before counts any more.
    func forgetListed() {
        listed = [:]
        relisted = []
    }

    /// The title `id` was listed with, while this conversation's ledger holds it.
    func title(of id: String) -> String? {
        switch ledger.resolve(id) {
        case .tab(let tabID): browser?.tab(tabID).map { $0.title ?? $0.url?.host() ?? "Tab" }
        case .page(let url, let title), .pageInProfile(let url, let title, _):
            title.isEmpty ? url.host() ?? url.absoluteString : title
        case nil: nil
        }
    }

    private enum Shown { case opened(String), failed(String) }

    /// Where a result opens: always in its own profile, so a page keeps its profile's sign-ins (must-have #3).
    /// - A tab open on this Mac: the window switches to it, in its space (another profile's favorite, in that
    ///   profile's most recently used space).
    /// - A page, or a tab open on another device: the profile's tab on this Mac already showing it is switched to.
    ///   Otherwise it opens as a new tab: in the current space when it's of the window's profile, else in its
    ///   profile's most recently used space, and the window switches there.
    private func show(_ target: AskTarget) -> Shown {
        guard let browser, !browser.isIncognito, let space else { return .failed("Nothing was opened.") }
        switch target {
        case .tab(let tabID):
            guard let tab = openTabs().first(where: { $0.id == tabID }) else { return .failed("That tab is closed.") }
            guard isOnThisMac(tab) else {
                guard let url = tab.url else { return .failed("That tab is closed.") }
                return show(.pageInProfile(url: url, title: tab.title ?? "", profileID: tab.profileID))
            }
            let title = tab.title ?? tab.url?.host() ?? "Tab"
            var home: String?
            if tab.spaceID == nil, tab.profileID != browser.currentSpace?.profileID {
                guard let recent = recentSpace(of: tab.profileID) else { return .failed("Nothing was opened.") }
                home = recent.id
            }
            browser.model.reveal(tab)
            browser.activate(tab, in: home)
            browser.model.showToast("Opened “\(title)”")
            return .opened(title)
        case .page(let url, let title):
            return show(.pageInProfile(url: url, title: title, profileID: space.profileID))
        case .pageInProfile(let url, let title, let profileID):
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return .failed("That page can't be opened.")
            }
            // Open here already (an earlier turn opened it): switch to that tab, no second copy.
            if let tab = openTabs().first(where: { isOnThisMac($0) && Self.shows($0, url, of: profileID) }) {
                return show(.tab(id: tab.id))
            }
            let name = title.isEmpty ? url.host() ?? url.absoluteString : title
            if profileID == browser.currentSpace?.profileID {
                // In the current space, whichever of the profile's spaces the page was read in.
                browser.openTab(url, below: browser.newTabAnchor)
            } else {
                guard let home = recentSpace(of: profileID),
                      let tab = browser.model.newTab(url, title: title.isEmpty ? nil : title, in: home.id) else {
                    return .failed("Nothing was opened.")
                }
                browser.activate(tab)
            }
            browser.commandMode = nil
            browser.model.showToast("Opened “\(name)”")
            return .opened(name)
        }
    }

    /// The profile's space holding its most recently used tab on this Mac; the first in the sidebar if none was used.
    private func recentSpace(of profileID: String) -> Space? {
        guard let model = browser?.model else { return nil }
        let used = { (space: Space) in
            (model.allTodayTabs(in: space) + model.allPinnedTabs(in: space)).compactMap(\.lastActiveAt).max() ?? .distantPast
        }
        return model.sidebar.spaces.filter { $0.profileID == profileID }
            .reduce(Space?.none) { best, space in best.map { used(space) > used($0) ? space : $0 } ?? space }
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
        return await context.readActivePage(session: session)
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
