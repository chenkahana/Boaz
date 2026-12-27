import BoazKit
import Foundation
#if BOAZ_CHROMIUM
import AppKit
import FoundationModels
import NaturalLanguage
import Observation

@Generable
nonisolated private struct PinNameSuggestion {
    @Guide(description: "Two or three words naming the site's function in its language. Empty if unclear.")
    var name: String
    @Guide(description: "A short verbatim phrase from the visible excerpt that supports the name. Empty if unclear.")
    var evidence: String
}
#endif

/// Suggests a short name for newly pinned tabs from the document already on screen at the time of pinning.
/// Only explicit acceptance writes a name. Missing or stale evidence leaves the saved title alone.
#if BOAZ_CHROMIUM
@Observable
#endif
final class PinnedTabNamer {
    static let shared = PinnedTabNamer()
    #if BOAZ_CHROMIUM
    @ObservationIgnored private weak var model: MacModel?
    #else
    private weak var model: MacModel?
    #endif

    func start(_ model: MacModel) { self.model = model }

    func committed(_ items: [SidebarItem], wasPinned: Set<String>) {
        #if BOAZ_CHROMIUM
        // Every tab switch commits its tab, so asking for Apple Intelligence's status waits for a newly pinned one.
        guard let model, items.contains(where: { !wasPinned.contains($0.id) && model.isInPinned($0) }),
              isEnabled else { return }
        var seen = Set<String>()
        func visit(_ item: SidebarItem) {
            guard item.deletedAt == nil, seen.insert(item.id).inserted,
                  !wasPinned.contains(item.id), model.isInPinned(item) else { return }
            if item.kind == .folder {
                model.sidebar.children(of: item.id).forEach(visit)
            } else if item.kind == .tab {
                enqueue(item)
            }
        }
        items.forEach(visit)
        #endif
    }

    /// Live-folder refreshes may reconsider a title only when its page is already on screen and eligible.
    func queue(_ ids: [String]) {
        #if BOAZ_CHROMIUM
        guard let model, isEnabled else { return }
        ids.compactMap(model.item).forEach(enqueue)
        #endif
    }

    #if BOAZ_CHROMIUM
    fileprivate struct Job {
        let item: SidebarItem
        let url: URL
        let navigationID: UInt64
        let viewGeneration: Int
        weak var browser: BrowserState?
        weak var page: ChromiumEnginePageAdapter?
    }

    struct Suggestion: Identifiable {
        let id = UUID()
        let title: String
        fileprivate let job: Job
    }

    @ObservationIgnored private var pending: [Job] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    private var offered: [ObjectIdentifier: Suggestion] = [:]

    func suggestion(in browser: BrowserState) -> Suggestion? {
        guard let suggestion = offered[ObjectIdentifier(browser)], suggestion.job.browser === browser,
              current(suggestion.job) != nil else { return nil }
        return suggestion
    }

    func invalidate(in browser: BrowserState) {
        let key = ObjectIdentifier(browser)
        if let offer = offered[key], offer.job.browser === browser, current(offer.job) == nil {
            offered[key] = nil
        }
    }

    func closeOffer(in browser: BrowserState) {
        let key = ObjectIdentifier(browser)
        if offered[key]?.job.browser === browser { offered[key] = nil }
    }

    func dismiss(in browser: BrowserState, id: UUID) {
        let key = ObjectIdentifier(browser)
        guard offered[key]?.id == id else { return }
        offered[key] = nil
    }

    func useName(in browser: BrowserState, id: UUID) {
        guard let suggestion = suggestion(in: browser), suggestion.id == id,
              browser.window?.isKeyWindow == true, var item = current(suggestion.job) else { return }
        dismiss(in: browser, id: id)
        item.title = suggestion.title
        model?.commit(item)
    }

    private var isEnabled: Bool {
        !UITestMode.isActive && (UserDefaults.standard.object(forKey: AIFeatures.preferenceKey) as? Bool ?? true)
            && AIFeatures.status == .available
    }

    private func enqueue(_ item: SidebarItem) {
        // ID is not a document identity. Never open a renderer or choose another page by hostname.
        guard let model, let savedURL = item.url else { return }
        for browser in model.openBrowsers where browser.window?.isKeyWindow == true && browser.isInView(item.id) {
            guard let page = browser.cachedChromiumPage(for: item.id),
                  let url = page.state.url, savedURL.isSamePage(as: url), !page.state.title.isEmpty,
                  item.title == page.state.title || item.title == savedURL.host() else { continue }
            let job = Job(item: item, url: url, navigationID: page.state.navigationID,
                          viewGeneration: page.viewGeneration, browser: browser, page: page)
            guard current(job) != nil else { continue }
            pending.removeAll { $0.item.id == item.id }
            pending.append(job)
            if worker == nil {
                worker = Task { [weak self] in
                    guard let self else { return }
                    await drain()
                }
            }
            break
        }
    }

    /// Check both the saved item and the live document again after every suspension.
    private func current(_ job: Job) -> SidebarItem? {
        guard !Task.isCancelled, isEnabled, let model, let browser = job.browser, let page = job.page,
              !browser.isIncognito, browser.isInView(job.item.id),
              browser.cachedChromiumPage(for: job.item.id) === page, page.viewGeneration == job.viewGeneration,
              let item = model.item(job.item.id), model.isInPinned(item),
              page.profile.id == item.profileID, !page.profile.isPrivate else { return nil }
        let state = page.state
        guard state.lifecycle == .active, !state.isLoading, !state.awaitingPaint, state.loadFailure == nil,
              PinNamePolicy.isCurrent(before: job.item, after: item, expectedURL: job.url, liveURL: state.url,
                                      expectedNavigation: job.navigationID, liveNavigation: state.navigationID),
              PageMemoryCapture.shared.canCapture(tabID: item.id, page: page, in: browser) else { return nil }
        return item
    }

    private func drain() async {
        defer { worker = nil }
        while !pending.isEmpty {
            let job = pending.removeFirst()
            guard current(job) != nil, let page = job.page,
                  case .string(let raw)? = try? await page.executeTrusted(
                    function: Self.visibleExcerpt, arguments: ["url": .string(job.url.absoluteString)]),
                  current(job) != nil else { continue }
            let excerpt = PinNamePolicy.normalize(String(raw.prefix(800)))
            guard excerpt.count >= 40 else { continue }
            let session = LanguageModelSession(model: .default, instructions: Self.instructions)
            let prompt = AIFeatures.delimited(excerpt.replacingOccurrences(
                of: "</?content>", with: "", options: [.regularExpression, .caseInsensitive]))
            guard let reply = try? await session.respond(to: prompt, generating: PinNameSuggestion.self).content,
                  let title = PinNamePolicy.accept(reply.name, evidence: reply.evidence, excerpt: excerpt),
                  let item = current(job), item.title != title, let browser = job.browser else { continue }
            // Keep the suggestion only in the originating window. No title write or sync until Use Name.
            let stale = offered.filter { current($0.value.job) == nil }.map(\.key)
            for key in stale { offered[key] = nil }
            offered[ObjectIdentifier(browser)] = Suggestion(title: title, job: job)
        }
    }

    private static let instructions = """
        Give this pinned page a short name for what the site is for, not an account, article headline, brand alone, or \
        person. Base it on the visible excerpt. Use exactly two or three words in its language. Do not include names \
        of people, account details, identifiers, or anything personal. Cite a short verbatim phrase from the excerpt \
        and reuse a meaningful word from that phrase in the name. \
        Return empty fields when the site's function is uncertain, the page is a sign-in gate, or the text is personal. \
        \(AIFeatures.untrustedContentRule)
        """

    /// Only bounded, rendered top-frame content, in the existing isolated world. No network or DOM writes.
    private static let visibleExcerpt = #"""
        ({url}) => {
            if (location.href !== new URL(url).href) return '';
            const visible = (el) => {
                if (el.closest('[hidden], [aria-hidden="true"], [inert], nav, header, footer, aside, form, dialog, [contenteditable], [role="dialog"]')) return false;
                return el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true });
            };
            for (const control of document.querySelectorAll('input[type="password"]')) {
                if (control.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return '';
            }
            const root = document.querySelector('main, [role="main"], article') || document.body;
            if (!root) return '';
            const nodes = root.querySelectorAll('h1, h2, h3, p');
            let result = '';
            for (let i = 0; i < Math.min(nodes.length, 80) && result.length < 800; i++) {
                const el = nodes[i];
                if (!visible(el) || el.querySelector('input, select, textarea, [contenteditable]')) continue;
                const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
                let text = '', visited = 0;
                for (let node = walker.nextNode(); node && visited++ < 80 && text.length < 240; node = walker.nextNode()) {
                    const parent = node.parentElement;
                    if (!parent || parent.closest('script, style, template, noscript') || !visible(parent)) continue;
                    const part = node.data.slice(0, 240 - text.length).trim();
                    if (part) text += (text ? ' ' : '') + part;
                }
                if (text) result += (result ? '\n' : '') + text;
            }
            return result.slice(0, 800);
        }
        """#
    #endif
}

#if BOAZ_CHROMIUM
/// Pure output filter. An evidence match only checks grounding, not the model's understanding of the page.
enum PinNamePolicy {
    static func isCurrent<Item: Equatable>(before: Item, after: Item, expectedURL: URL, liveURL: URL?,
                                          expectedNavigation: UInt64, liveNavigation: UInt64) -> Bool {
        before == after && expectedURL == liveURL && expectedNavigation == liveNavigation
    }

    static func accept(_ name: String, evidence: String, excerpt: String) -> String? {
        let title = normalize(name)
        let quote = normalize(evidence)
        let source = normalize(excerpt)
        guard !title.isEmpty, title.count <= 48, (10...160).contains(quote.count),
              source.range(of: quote, options: [.caseInsensitive, .literal]) != nil,
              title.unicodeScalars.allSatisfy({
                  CharacterSet.letters.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
                      || [" ", "-", "'", "’"].contains($0)
              }) else { return nil }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = title
        let words = tokenizer.tokens(for: title.startIndex..<title.endIndex).map {
            title[$0].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        guard (2...3).contains(words.count), Set(words).count == words.count,
              title.first?.isLetter == true, title.last?.isLetter == true else { return nil }
        let unrelated = ["home page", "welcome page", "website home", "sign in", "log in", "account settings"]
        guard !unrelated.contains(title.lowercased()) else { return nil }
        // Require at least one substantive word from the cited phrase, rather than accepting an unrelated label
        // with any valid quote. The model may still paraphrase the rest (e.g. "find" -> "finder").
        tokenizer.string = quote
        let cited = Set(tokenizer.tokens(for: quote.startIndex..<quote.endIndex).map {
            quote[$0].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        })
        let filler: Set<String> = ["and", "the", "for", "with", "from", "this", "that", "your", "una", "para", "con", "los", "las", "del"]
        guard words.contains(where: { $0.count >= 3 && !filler.contains($0) && cited.contains($0) }) else { return nil }
        return title
    }

    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
#endif
