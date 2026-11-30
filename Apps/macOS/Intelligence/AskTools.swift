import BoazKit
import Foundation
import FoundationModels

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
    /// words. Each list is the profile's own; history and memory skip pages already open.
    func candidates(for query: String, limit: Int = 5) async -> AskCandidates {
        let terms = PageMemoryRetrieval.terms(from: query)
        guard let browser, let space, !browser.isIncognito, !terms.isEmpty else { return AskCandidates() }
        let allTabs = profileTabs()
        let tabs = Self.rank(allTabs.filter { $0.id != browser.activeTabID }, terms: terms).prefix(limit)
        let profileID = space.profileID
        let memory = await PageMemoryCapture.shared.search(query, in: space, limit: limit)
            .filter { $0.page.profileID == profileID }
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
        return AskCandidates(tabs: Array(tabs), memory: memory.filter { hit in
            !allTabs.contains { $0.url?.isSamePage(as: hit.page.url) == true }
        }, history: history)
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

    // MARK: Formatting

    func tabsOutput(_ tabs: [SidebarItem]) -> String {
        let model = browser?.model
        let summaries = tabs.map { tab in
            AskTabSummary(tabID: tab.id, title: tab.title ?? tab.url?.host() ?? "", host: tab.url?.host() ?? "",
                          spaceName: tab.spaceID.flatMap { model?.space($0)?.title } ?? "Favorites",
                          lastActiveAt: tab.lastActiveAt)
        }
        return AskToolOutput.tabs(summaries, ledger: &ledger, now: .now)
    }

    func pagesOutput(memory: [PageMemoryHit], history: [HistoryVisit]) -> String {
        let pages = memory.map { hit in
            AskMemoryItem(source: .pageMemory, title: hit.page.title, host: hit.page.host, url: hit.page.url,
                          snippet: String(hit.snippet.prefix(160)), date: hit.page.lastVisitedAt)
        }
        let visits = history.map { visit in
            AskMemoryItem(source: .history, title: visit.title ?? visit.url.absoluteString,
                          host: visit.url.host() ?? "", url: visit.url, snippet: nil, date: visit.visitedAt)
        }
        return AskToolOutput.memory(pages + visits, ledger: &ledger, now: .now)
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

    func listTabs(matching query: String) async -> String {
        var tabs = profileTabs()
        let ranked = Self.rank(tabs, terms: PageMemoryRetrieval.terms(from: query))
        if !ranked.isEmpty { tabs = ranked }
        return await Self.fitting(min(tabs.count, 30), tokens: AIFeatures.contextSize / 5) {
            tabsOutput(Array(tabs.prefix($0)))
        }
    }

    func searchMemory(_ query: String) async -> String {
        let found = await candidates(for: query)
        let pages = await Self.fitting(max(found.memory.count, found.history.count), tokens: AIFeatures.contextSize / 5) {
            pagesOutput(memory: Array(found.memory.prefix($0)), history: Array(found.history.prefix($0)))
        }
        return memoryOn ? pages : AskToolOutput.memoryOff + "\n" + pages
    }

    func readActivePage() async -> String {
        let unreadable = "The active tab can't be read."
        #if BOAZ_CHROMIUM
        // Only the conversation's own profile's page, even when the window moved to another profile's space.
        guard let browser, !browser.isIncognito, let space, showsOwnProfile(browser, space),
              let tab = browser.activeTab, !browser.isPrivate(tab), tab.profileID == space.profileID,
              let engine = try? browser.enginePage(for: tab),
              let page = engine.adapter as? ChromiumEnginePageAdapter, !page.profile.isPrivate,
              let text = try? await PageText.extractThrowing(from: page) else { return unreadable }
        let fitted = await AIFeatures.fit(text.text, tokens: AIFeatures.contextSize / 3)
        return AskToolOutput.page(title: text.title, host: text.host, text: fitted.text)
        #else
        return unreadable
        #endif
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

/// The deterministic matches the command bar shows while asking, and the model reads first.
struct AskCandidates {
    var tabs: [SidebarItem] = []
    var memory: [PageMemoryHit] = []
    var history: [HistoryVisit] = []
    var isEmpty: Bool { tabs.isEmpty && memory.isEmpty && history.isEmpty }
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
