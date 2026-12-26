import AppKit
import BoazKit
import SwiftUI

/// Arc's command bar (⌘T new tab, ⌘L current tab, ⌃⇧= split): a floating field that searches open and pinned
/// tabs, the search engine's suggestions and history, or goes to an address / search.
struct CommandBar: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if BOAZ_CHROMIUM
    private static let backing = 0.92
    #else
    private static let backing = 0.0
    #endif
    let mode: BrowserState.CommandMode
    /// What the field shows: `query`, or the selected row's text while the arrow keys preview it.
    @State private var text = ""
    /// What was typed. Rows match this, so previewing a row doesn't change them.
    @State private var query = ""
    @State private var selection = 0
    @State private var resumeWindowID = UUID()
    /// The rows as they were when a preview began; answers landing meanwhile wait until the next edit or row 1.
    @State private var frozen: [Suggestion]?
    @State private var frozenScope: ResumeScope?
    @State private var history: [HistoryVisit] = []
    /// Pages remembered by Page Memory that match by meaning, not only by their words.
    @State private var memory: [PageMemoryHit] = []
    /// Where the pointer was when it last picked a row. Rows appearing under a resting pointer report a hover too,
    /// so only a pointer that has moved since takes the selection, as in Spotlight.
    @State private var pointer = NSEvent.mouseLocation
    /// Settings › Sidebar text size, the Mac's text size for all of Boaz's chrome (`ChromeType`).
    @AppStorage(Preferences.sidebarTextSizeKey) private var textSize = SidebarStyle.defaultTextSize
    @FocusState private var focused: Bool
    /// Ask mode (⇥ or the last row): the on-device model finds the person's own tab or page. Nothing typed while
    /// asking goes to the search engine.
    @State private var asking = false
    @State private var askTask: Task<Void, Never>?
    @State private var askStatus: AskStatus?
    /// The glyph slot's working indicator and resolve (CK-246). Availability of a result never waits on it.
    @State private var askClock = AskCapsuleClock()
    /// The deterministic matches shown while asking, clickable whatever the model does.
    @State private var askRows: [AskRow] = []
    /// Goes up when history is deleted while the bar is open, so its rows are looked up again.
    @State private var historyDeletions = 0
    /// The current space's conversation, taken when Ask mode begins.
    @State private var conversation: AskConversation?

    /// `.answered`: the model answered and opened nothing, so its matches stay listed under the answer.
    enum AskStatus: Equatable { case running, answered(String), nothing, failed(String) }

    enum Suggestion: Identifiable {
        case go(URL, label: String, isSearch: Bool)
        case tab(SidebarItem, resume: NewTabResumePolicy.Reason? = nil)
        case search(String)
        case history(HistoryVisit)
        case memory(PageMemoryHit)
        case ask(String)

        var id: String {
            switch self {
            case .go(let url, _, _): "go:\(url.absoluteString)"
            case .tab(let tab, _): "tab:\(tab.id)"
            case .search(let suggestion): "search:\(suggestion)"
            case .history(let visit): "history:\(visit.id)"
            case .memory(let hit): "memory:\(hit.page.id)"
            case .ask(let question): "ask:\(question)"
            }
        }

        /// What the field shows while this row is selected: what was typed for the first row.
        func preview(typed: String) -> String {
            switch self {
            case .go, .ask: typed
            case .tab(let tab, _): tab.url?.absoluteString ?? typed
            case .search(let suggestion): suggestion
            case .history(let visit): visit.url.absoluteString
            case .memory(let hit): hit.page.url.absoluteString
            }
        }
    }

    private struct ResumeScope: Equatable {
        let mode: BrowserState.CommandMode?
        let commandSession: UUID
        let spaceID: String?
        let profileID: String?
    }

    private var resumeScope: ResumeScope {
        let space = browser.currentSpace
        return ResumeScope(mode: browser.commandMode, commandSession: browser.commandSession,
                           spaceID: space?.id, profileID: space?.profileID)
    }

    private var resumeContext: NewTabResumePolicy.Context? {
        guard mode == .newTab, browser.commandMode == .newTab, !asking, !browser.isIncognito, query.isEmpty,
              (browser.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        let scope = resumeScope
        return NewTabResumePolicy.Context(windowID: resumeWindowID, sessionID: scope.commandSession,
                                          spaceID: scope.spaceID, profileID: scope.profileID,
                                          activeTabID: browser.activeTabID, isRegularUntypedNewTab: true)
    }

    private var displayedSuggestions: [Suggestion] {
        if let frozen, frozenScope == nil || frozenScope == resumeScope { return frozen }
        return suggestions
    }

    var body: some View {
        let tint = SpaceStyle(browser.currentSpace, scheme: scheme).tint
        let suggestions = displayedSuggestions
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .onTapGesture { browser.commandMode = nil }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if asking {
                        AskGlyphSlot(clock: askClock, tint: tint, size: ChromeType(base: textSize).scaled(17))
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: ChromeType(base: textSize).scaled(17), weight: .medium))
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                    }
                    if asking {
                        Text("Ask")
                            .font(ChromeType(base: textSize).commandCaption.weight(.semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(tint.opacity(0.18), in: .rect(cornerRadius: Radius.row, style: .continuous))
                            .accessibilityLabel("Ask mode")
                    }
                    #if BOAZ_CHROMIUM
                    if let field = browser.chromiumAddressField {
                        ChromiumAddressField(field: field, text: fieldText, placeholder: placeholder,
                            moveUp: { select(selection - 1, in: suggestions) },
                            moveDown: { select(selection + 1, in: suggestions) },
                            submit: { submit(suggestions) },
                            cancel: { if asking { leaveAsk() } else { browser.commandMode = nil } },
                            tab: { enterAsk() },
                            deleteBackwardOnEmpty: { guard asking else { return false }; leaveAsk(); return true },
                            fontSize: ChromeType(base: textSize).commandFieldSize)
                    } else {
                        plainField(suggestions)
                    }
                    #else
                    plainField(suggestions)
                    #endif
                }
                .padding(.horizontal, 18).frame(height: 56)
                if asking, askStatus != nil || !PageMemoryCapture.shared.isEnabled {
                    Divider().opacity(0.5)
                    // A long answer scrolls in the room the rows below leave.
                    ViewThatFits(in: .vertical) {
                        askStatusRow
                        ScrollView { askStatusRow }.frame(minHeight: 60)
                    }
                    .layoutPriority(-1)
                }
                if !suggestions.isEmpty {
                    Divider().opacity(0.5)
                    VStack(spacing: 2) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                            Button { run(suggestion) } label: {
                                SuggestionRow(suggestion: suggestion, place: place(of: suggestion), selected: index == selection,
                                              tint: tint)
                            }
                            .buttonStyle(.plain)
                            .onMiddleClick(destination(of: suggestion).map { url in {
                                browser.openInNewTab(url, below: browser.newTabAnchor)
                                browser.commandMode = nil
                            } })
                            .accessibilityAddTraits(index == selection ? .isSelected : [])
                            .onContinuousHover { phase in
                                guard case .active = phase, NSEvent.mouseLocation != pointer else { return }
                                pointer = NSEvent.mouseLocation
                                selection = index
                            }
                            .modifier(AskChipReveal(enabled: asking,
                                                    delay: index < AskCapsuleMotion.maxChips ? askClock.chipDelay(index: index) : 0))
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: 620)
            .glassEffect(.regular, in: .rect(cornerRadius: Radius.panel))
            // Glass can't sample Chromium's page layer, so without a backing the page reads straight through; with
            // Reduce Transparency both builds show the same solid bar.
            .background(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                .fill(.background.opacity(reduceTransparency ? 1 : Self.backing)))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.35)))
            .shadow(color: tint.opacity(0.25), radius: 30)
            .shadow(color: Theme.indigo(12).opacity(0.24), radius: 40, y: 20)
            .padding(.top, 110)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.commandBar")
        .onDisappear { stopAsking(); askClock.close() }
        // Ask is about the current space: moving to another one ends the question asked in the last.
        .onChange(of: browser.spaceID) {
            // The dots stop at once; the bar then leaves Ask as before. The notice is the existing toast, shown
            // after the switch with its normal timeout: no persistent row, no layout change.
            if asking, conversation?.spaceID != browser.spaceID {
                askClock.resolve(.stopped, at: AskCapsuleClock.now)
                // The aborted question belongs to the Space it was asked in: reset only its input and the
                // suggestions derived from it, so the new Space's bar starts empty. Ordinary search is untouched.
                query = ""
                browser.searchSuggestions.clear()
                leaveAsk()
                model.showToast("Stopped when you switched spaces.",
                                scope: .init(browser: ObjectIdentifier(browser), space: browser.spaceID))
            }
        }
        .onChange(of: resumeScope) {
            // Do not keep a preview's selected index or field text when its underlying window scope changed.
            guard !asking, frozen != nil, let frozenScope, frozenScope != resumeScope else { return }
            frozen = nil
            self.frozenScope = nil
            selection = 0
            text = query
            showTextInField()
        }
        .onAppear {
            if mode == .currentTab { text = browser.activeURL?.absoluteString ?? ""; query = text }
            if !browser.isIncognito { browser.searchSuggestions.warm(Preferences.searchEngine) }
        }
        // While the web view is first responder, SwiftUI can report the field focused and the keys still go to the
        // page. So the web view gives the keyboard up, and the field is asked until AppKit's first responder is its
        // editor. Another field that had the keyboard (the find bar) doesn't count.
        .task {
            let otherField = fieldEditorOwner
            // A bar still closing while the next one opens leaves the keyboard and the held keys to that one.
            let session = browser.commandSession
            // Keys typed meanwhile were held for the field (`BrowserState.beginTypeAhead`).
            defer { if browser.commandSession == session { takeTypeAhead() } }
            for _ in 0..<10 {
                if browser.commandSession != session || fieldHasKeyboard(besides: otherField) { return }
                #if BOAZ_CHROMIUM
                if let field = browser.chromiumAddressField {
                    if field.window === browser.window, field.window?.makeFirstResponder(field) == true {
                        field.selectText(nil)
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    continue
                }
                #endif
                if focused {
                    // Asking again only takes effect once SwiftUI has seen the field unfocused.
                    focused = false
                } else {
                    browser.window?.makeFirstResponder(nil)
                    focused = true
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            if browser.commandSession == session, !fieldHasKeyboard(besides: otherField) {
                #if BOAZ_CHROMIUM
                if let field = browser.chromiumAddressField {
                    if field.window === browser.window { field.window?.makeFirstResponder(field) }
                } else { focused = true }
                #else
                focused = true
                #endif
            }
        }
        // History is looked up once typing pauses, off the main thread.
        .onReceive(NotificationCenter.default.publisher(for: PageMemoryCapture.didForgetHistory)) { _ in
            // A deleted page can't stay listed, not even in the rows kept for a preview.
            history = []
            memory = []
            askRows = []
            if asking {
                // A question under way could still open a deleted page.
                stopAsking()
                askClock.resolve(.cancelled, at: AskCapsuleClock.now)
                askStatus = nil
            }
            if frozen != nil {
                frozen = nil
                frozenScope = nil
                selection = asking ? -1 : 0
                text = query
                showTextInField()
            }
            historyDeletions += 1
        }
        .task(id: "\(historyDeletions) \(query)") {
            let query = self.query.trimmingCharacters(in: .whitespaces)
            guard !browser.isIncognito, query.count >= 2 else { history = []; memory = []; return }
            // Until the lookup lands, only rows that still match are offered.
            history.removeAll { !$0.matches(query) }
            memory.removeAll {
                !$0.page.title.localizedCaseInsensitiveContains(query)
                    && !$0.page.url.absoluteString.localizedCaseInsensitiveContains(query)
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            // What was looked up before a deletion can still hold what it deleted.
            let deletions = historyDeletions
            let found = await model.historySuggestions(query)
            if !Task.isCancelled, deletions == historyDeletions { history = found }
            let pages = await PageMemoryCapture.shared.search(query, in: browser.currentSpace)
            if !Task.isCancelled, deletions == historyDeletions { memory = pages }
        }
        // While asking, the rows are the deterministic candidates, looked up once typing pauses.
        .task(id: asking ? "\(historyDeletions) \(query)" : nil) {
            guard asking, let conversation else { askRows = []; return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let deletions = historyDeletions
            let rows = await conversation.rows(for: query)
            if !Task.isCancelled, deletions == historyDeletions { askRows = rows }
        }
    }

    /// The SwiftUI field, where the Chromium build's AppKit field isn't available.
    private func plainField(_ suggestions: [Suggestion]) -> some View {
        TextField(placeholder, text: fieldText)
            .textFieldStyle(.plain)
            .font(ChromeType(base: textSize).commandField)
            .focused($focused)
            .onSubmit { submit(suggestions) }
            .onKeyPress(.downArrow) { select(selection + 1, in: suggestions); return .handled }
            .onKeyPress(.upArrow) { select(selection - 1, in: suggestions); return .handled }
            .onKeyPress(.escape) {
                if asking { leaveAsk() } else { browser.commandMode = nil }
                return .handled
            }
            .onKeyPress(.tab) { enterAsk() ? .handled : .ignored }
            .onKeyPress(.delete) {
                guard asking, text.isEmpty else { return .ignored }
                leaveAsk()
                return .handled
            }
            .accessibilityIdentifier("control.commandBar.field")
    }

    private var askStatusRow: some View {
        HStack(spacing: 10) {
            switch askStatus {
            case .running:
                // The glyph slot carries the dots; under the static fallback the row shows the ellipsis instead.
                if askClock.staticFallback {
                    Image(systemName: "ellipsis").frame(width: 20)
                        .accessibilityIdentifier("askStatus.ellipsis")
                } else {
                    Color.clear.frame(width: 20)
                }
                Text("Looking through your tabs and pages…")
            case .answered(let answer):
                Image(systemName: "sparkles").frame(width: 20)
                Text(AskAnswerText.rendered(answer))
                    .transition(.opacity.combined(with: .offset(y: askClock.answerRise)))
            case .nothing:
                Image(systemName: "questionmark.circle").frame(width: 20)
                Text("Nothing matched in your tabs or pages.")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle").frame(width: 20)
                Text(message)
            case nil:
                Image(systemName: "info.circle").frame(width: 20)
                Text(AskToolOutput.memoryOff)
            }
            Spacer(minLength: 0)
        }
        .font(ChromeType(base: textSize).commandRow)
        .foregroundStyle(.secondary)
        .lineLimit(16)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func takeTypeAhead() {
        let (typed, clear, submit) = browser.endTypeAhead()
        // ⌘L's address is selected on focus, so typing (or Delete) replaces it.
        edit(mode == .currentTab && (clear || !typed.isEmpty) ? typed : text + typed)
        if clear || !typed.isEmpty { showTextInField() }
        // With nothing typed, Return only means something for ⌘L's address.
        if submit, !text.isEmpty { run(suggestions.first) }
    }

    /// Typing in the field: the text becomes the query, matched afresh from the first row.
    private var fieldText: Binding<String> {
        Binding(get: { text }, set: { edit($0) })
    }

    private func edit(_ newText: String) {
        guard newText != text else { return }
        text = newText
        query = newText
        selection = asking ? -1 : 0
        frozen = nil
        frozenScope = nil
        if asking {
            // A new question: the last one's run and answer no longer apply.
            stopAsking()
            askClock.resolve(.cancelled, at: AskCapsuleClock.now)
            askStatus = nil
        }
        // Neither Incognito typing, nor an address, nor a question asked of Boaz is sent to the search engine.
        if asking || browser.isIncognito || SearchSuggestions.looksLikeAddress(newText) {
            browser.searchSuggestions.clear()
        } else {
            browser.searchSuggestions.update(newText, engine: Preferences.searchEngine)
        }
    }

    /// Selects a row and shows its text in the field, as Chrome's address bar does; the rows stay as they are.
    private func select(_ index: Int, in suggestions: [Suggestion]) {
        // While asking, no row is selected until an arrow picks one, so Return asks; ↑ from the first goes back.
        if asking, index == -1, selection == 0 {
            selection = -1
            frozen = nil
            frozenScope = nil
            text = query
            showTextInField()
            return
        }
        guard index != selection, suggestions.indices.contains(index) else { return }
        selection = index
        frozen = index == 0 && !asking ? nil : frozen ?? suggestions
        if frozen == nil {
            frozenScope = nil
        } else if frozenScope == nil, suggestions.contains(where: { if case .tab(_, .some) = $0 { true } else { false } }) {
            frozenScope = resumeScope
        }
        text = suggestions[index].preview(typed: query)
        showTextInField()
    }

    /// Puts `text` in the Chromium field's editor with the caret at the end; the binding alone would keep the old
    /// caret position.
    private func showTextInField() {
        #if BOAZ_CHROMIUM
        if let field = browser.chromiumAddressField,
           let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            editor.string = text
            field.stringValue = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        #endif
    }

    /// Whether typing reaches the field: AppKit's first responder is a text field's editor, not the web view, and
    /// not `otherField`'s.
    private func fieldHasKeyboard(besides otherField: NSTextField?) -> Bool {
        #if BOAZ_CHROMIUM
        if let field = browser.chromiumAddressField { return fieldEditorOwner === field }
        #endif
        guard focused, let owner = fieldEditorOwner else { return false }
        return owner !== otherField
    }

    /// The text field whose editor is AppKit's first responder.
    private var fieldEditorOwner: NSTextField? {
        guard let editor = browser.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.delegate as? NSTextField
    }

    private var icon: String {
        switch mode {
        case .newTab: browser.isIncognito ? "eyeglasses" : "magnifyingglass"
        case .currentTab: "arrow.turn.down.right"
        case .split: "rectangle.split.2x1"
        }
    }

    private var placeholder: String {
        if asking { return "Ask about your tabs and pages" }
        return switch mode {
        case .newTab: "Search or enter address"
        case .currentTab: "Go to…"
        case .split: "Open in split view…"
        }
    }

    private var suggestions: [Suggestion] {
        let query = self.query.trimmingCharacters(in: .whitespaces)
        if asking {
            return askRows.map { row -> Suggestion in
                switch row {
                case .tab(let tab): .tab(tab)
                case .memory(let hit): .memory(hit)
                case .history(let visit): .history(visit)
                }
            }
        }
        var result: [Suggestion] = []
        let engine = Preferences.searchEngine
        if let url = SearchInput.url(for: query, searchTemplate: engine.template, schemes: SearchInput.typedSchemes) {
            let isSearch = url.absoluteString.hasPrefix(engine.template.replacingOccurrences(of: "%@", with: ""))
            result.append(.go(url, label: isSearch ? "Search \(engine.name) for “\(query)”" : url.absoluteString,
                              isSearch: isSearch))
        }
        // Skip tab matching while the field still holds the current page's own URL (⌘L).
        let currentURL = browser.activeURL?.absoluteString
        guard query != currentURL else { return result }
        let tabs = openTabs.filter { tab in
            tab.id != browser.activeTabID && (query.isEmpty
                || (tab.title ?? "").localizedCaseInsensitiveContains(query)
                || (tab.url?.absoluteString ?? "").localizedCaseInsensitiveContains(query))
        }
        let shownTabs = tabs.prefix(query.isEmpty ? 6 : 4)
        let reasons = NewTabResumePolicy.reasons(in: resumeContext) {
            shownTabs.map { browser.resumeCandidate($0) }
        }
        result += shownTabs.map { tab in .tab(tab, resume: reasons.first { $0.tabID == tab.id }) }
        let typed = query.lowercased()
        result += browser.searchSuggestions.suggestions.filter { $0.lowercased() != typed }.prefix(4)
            .map(Suggestion.search)
        let tabURLs = Set(openTabs.compactMap(\.url))
        let visits = history.filter { !tabURLs.contains($0.url) }.prefix(3)
        result += visits.map(Suggestion.history)
        let shownURLs = Array(tabURLs) + visits.map(\.url)
        result += memory.filter { hit in !shownURLs.contains { $0.isSamePage(as: hit.page.url) } }.prefix(2)
            .map(Suggestion.memory)
        if canAsk, !query.isEmpty, !SearchSuggestions.looksLikeAddress(query) { result.append(.ask(query)) }
        return result
    }

    /// Ask runs only from a new tab's bar, and only where `BrowserState.canAsk`.
    private var canAsk: Bool { mode == .newTab && browser.canAsk }

    /// ⇥: Ask mode, for a question or an empty field (so a question can be typed after it); never for an address.
    private func enterAsk() -> Bool {
        if asking { return true }
        let typed = query.trimmingCharacters(in: .whitespaces)
        guard canAsk, typed.isEmpty || !SearchSuggestions.looksLikeAddress(typed),
              let conversation = browser.askConversation() else { return false }
        self.conversation = conversation
        asking = true
        selection = -1
        frozen = nil
        frozenScope = nil
        text = query
        showTextInField()
        browser.searchSuggestions.clear()
        conversation.prewarm(for: .commandBar)
        return true
    }

    /// Ends the question in flight: its task, and at once its tools, so a late `openTab` opens nothing.
    private func stopAsking() {
        // Only the bar's own question: the panel may be answering in the same conversation.
        guard let askTask else { return }
        askTask.cancel()
        self.askTask = nil
        conversation?.cancel()
    }

    /// Escape, or Delete in an empty field: back to addresses and search. The question isn't sent to the search
    /// engine; only typing after this is.
    private func leaveAsk() {
        stopAsking()
        askClock.close()
        askStatus = nil
        askRows = []
        asking = false
        selection = 0
        frozen = nil
        frozenScope = nil
        text = query
        showTextInField()
    }

    /// Return: the selected row, or while asking with no row picked, the question.
    private func submit(_ suggestions: [Suggestion]) {
        // A Space change can redraw before onChange resets the old selected index.
        if let frozenScope, frozenScope != resumeScope { return }
        if asking, !suggestions.indices.contains(selection) { runAsk(); return }
        run(suggestions.indices.contains(selection) ? suggestions[selection] : nil)
    }

    /// Asks the on-device model. It opens what it picks (the bar closes then) or answers; when it opens nothing,
    /// the candidates stay for the person to pick, so nothing wrong opens on its own.
    private func runAsk() {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, let conversation else { return }
        // The panel may be answering in this space's conversation.
        guard !conversation.isAnswering else {
            askStatus = .failed("Boaz is still answering the last question.")
            return
        }
        // Apple Intelligence went away since Ask began (turned off, or the model is being updated).
        askClock.configure(available: browser.canAsk, reduceMotion: reduceMotion || UITestMode.forcesReduceMotion,
                           lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled || UITestMode.forcesLowPower,
                           reduceTransparency: reduceTransparency)
        guard browser.canAsk else {
            // Never enters the working state: no dots, just the note.
            askClock.submit(at: AskCapsuleClock.now)
            askStatus = .failed("Apple Intelligence isn't available right now. Pick a match below.")
            return
        }
        askTask?.cancel()
        askStatus = .running
        askClock.submit(at: AskCapsuleClock.now)
        askTask = Task {
            let outcome = await conversation.ask(question, from: .commandBar)
            guard !Task.isCancelled else { return }
            askTask = nil
            // The window moved to another space or AI was turned off meanwhile: nothing here changes.
            guard browser.canAsk, browser.spaceID == conversation.spaceID else {
                askClock.close()
                askStatus = nil
                return
            }
            switch outcome {
            case .opened:
                askClock.close()
                browser.commandMode = nil
            case .answered(let answer) where !askRows.isEmpty:
                // Nothing opened, whatever the answer says: the matches stay a click or a Return away.
                askClock.resolve(.answered, at: AskCapsuleClock.now)
                withMotion(.standard) { askStatus = .answered(answer) }
            case .answered:
                // The exchange continues in the chat panel, which shows this space's conversation.
                askClock.close()
                browser.commandMode = nil
                withMotion(.emphasized) { browser.askPanelVisible = true }
            case .nothing:
                askClock.resolve(.nothing, at: AskCapsuleClock.now)
                askStatus = .nothing
            case .failed(let message):
                askClock.resolve(.failed, at: AskCapsuleClock.now)
                askStatus = .failed(message)
            }
        }
    }

    private var openTabs: [SidebarItem] {
        if browser.isIncognito { return browser.incognitoTabs }
        guard let space = browser.currentSpace else { return [] }
        return model.allTodayTabs(in: space) + model.allPinnedTabs(in: space) + model.favorites(profileID: space.profileID)
    }

    /// While asking, a row's device and space (`AskConversation.place`); otherwise a remembered page's, when another
    /// device read it.
    private func place(of suggestion: Suggestion) -> String? {
        if asking, let conversation, let row = askRow(suggestion) { return conversation.place(of: row) }
        guard case .memory(let hit) = suggestion, let device = hit.page.sourceDeviceID, device != model.deviceID
        else { return nil }
        return AskOrigin.of(deviceID: device, spaceID: hit.page.spaceID, profileID: hit.page.profileID,
                            in: model.sidebar, localDeviceID: model.deviceID).label
    }

    private func askRow(_ suggestion: Suggestion) -> AskRow? {
        switch suggestion {
        case .tab(let tab, nil): .tab(tab)
        case .tab(_, .some): nil
        case .memory(let hit): .memory(hit)
        case .history(let visit): .history(visit)
        case .go, .search, .ask: nil
        }
    }

    private func run(_ suggestion: Suggestion?) {
        guard let suggestion else { return }
        // Asking, a row opens in its own profile, as the model's pick would.
        if asking, let conversation, let row = askRow(suggestion) {
            conversation.open(row)
            browser.commandMode = nil
            return
        }
        // A rendered reason can only use regular new-tab routing, even if a click outlives its row.
        if case .tab(_, let reason?) = suggestion {
            var target: SidebarItem?
            guard NewTabResumePolicy.canActivate(reason, in: resumeContext, resolve: { id in
                target = browser.tab(id)
                return target.map { browser.resumeCandidate($0) }
            }), let target else { return }
            model.reveal(target)
            browser.activate(target)
            return
        }
        switch suggestion {
        case .ask:
            if enterAsk() { runAsk() }
            return
        case .go(let url, _, _): open(url)
        case .search(let suggestion):
            // Like iOS, a suggestion opens as if typed: a suggested address goes to the site.
            guard let url = SearchInput.url(for: suggestion, searchTemplate: Preferences.searchEngine.template,
                                            schemes: SearchInput.typedSchemes) else { return }
            open(url)
        case .history(let visit): open(visit.url)
        case .memory(let hit): open(hit.page.url)
        case .tab(let tab, _):
            model.reveal(tab)
            if mode == .split { browser.openInSplit(tab) } else { browser.activate(tab) }
        }
        browser.commandMode = nil
    }

    /// Where a suggestion leads, for a middle click; none for one that switches tabs or asks. None while asking, too:
    /// an Ask result can come from another profile, and only its own opener keeps it there.
    private func destination(of suggestion: Suggestion) -> URL? {
        guard !asking else { return nil }
        return switch suggestion {
        case .go(let url, _, _): url
        case .search(let suggestion):
            SearchInput.url(for: suggestion, searchTemplate: Preferences.searchEngine.template,
                            schemes: SearchInput.typedSchemes)
        case .history(let visit): visit.url
        case .memory(let hit): hit.page.url
        case .tab, .ask: nil
        }
    }

    /// Site rules never apply to a tab opened here: only links from other apps are routed.
    private func open(_ url: URL) {
        switch mode {
        case .newTab:
            browser.openTab(url, below: browser.newTabAnchor)
        case .currentTab: browser.load(url)
        case .split: browser.openInSplit(url)
        }
    }
}

private struct SuggestionRow: View {
    @AppStorage(Preferences.sidebarTextSizeKey) private var textSize = SidebarStyle.defaultTextSize
    let suggestion: CommandBar.Suggestion
    /// The row's device and space, when it says one.
    var place: String?
    let selected: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            switch suggestion {
            case .go(let url, let label, let isSearch):
                Image(systemName: isSearch ? "magnifyingglass" : "globe").frame(width: 20)
                Text(label).lineLimit(1)
                Spacer()
                Text(isSearch ? "Search" : url.host() ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            case .tab(let tab, let resume):
                SiteMonogram(url: tab.url, tint: tint, size: 20)
                Text(tab.title ?? tab.url?.host() ?? "New Tab").lineLimit(1)
                Spacer()
                if resume != nil {
                    Text("Open in this Space").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(-1)
                        .accessibilityLabel("Open in this Space, Switch to Tab")
                } else {
                    Text(place.map { "Tab · \($0)" } ?? "Switch to Tab").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            case .search(let suggestion):
                Image(systemName: "magnifyingglass").frame(width: 20)
                Text(suggestion).lineLimit(1)
                Spacer()
                Text("Search").font(.caption).foregroundStyle(.secondary)
            case .history(let visit):
                Image(systemName: "clock").frame(width: 20)
                Text(visit.title ?? visit.url.absoluteString).lineLimit(1)
                Spacer()
                // Safari's word: a history row is told apart from a typed address, which also shows a host.
                Text("History · \(place ?? visit.url.host() ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            case .memory(let hit):
                Image(systemName: "doc.text.magnifyingglass").frame(width: 20)
                Text(hit.page.title.isEmpty ? hit.page.url.absoluteString : hit.page.title).lineLimit(1)
                Spacer()
                Text("From your pages · \(place ?? hit.page.host)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            case .ask(let question):
                Image(systemName: "sparkles").frame(width: 20)
                Text("Ask Boaz “\(question)”").lineLimit(1)
                Spacer()
                Text("Ask · ⇥").font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(ChromeType(base: textSize).commandRow)
        .padding(.horizontal, 12).frame(height: 36)
        .background(selected ? tint.opacity(0.22) : .clear, in: .rect(cornerRadius: Radius.row, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Ask's matches (CK-246): the first four follow the answer 30 ms apart. Under the static fallback the delay is zero,
/// so they all appear together; other suggestions are not affected (`enabled` is false outside Ask).
private struct AskChipReveal: ViewModifier {
    let enabled: Bool
    let delay: TimeInterval
    @State private var shown = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(shown ? 1 : 0)
                .onAppear {
                    withAnimation(Motion.standard.animation.delay(delay)) { shown = true }
                }
        } else {
            content
        }
    }
}
