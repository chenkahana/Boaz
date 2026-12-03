import AppKit
import BoazKit
import SwiftUI

extension BrowserState {
    /// View › Ask Boaz: shows or hides the chat panel beside the page.
    func toggleAskPanel() {
        guard askPanelVisible || AskChatPanel.isAvailable(self) else { return }
        withMotion(.emphasized) { askPanelVisible.toggle() }
    }
}

/// Ask Boaz as a chat: a column beside the web card with the current space's conversation, the same one the
/// command bar's Ask mode adds to. In memory only; never in Incognito, never with "Show AI features" off.
struct AskChatPanel: View {
    static let width: CGFloat = 340

    /// Whether Ask Boaz has any UI: "Show AI features" is on and this Mac can run Apple Intelligence.
    static var isOffered: Bool {
        AIFeatures.showsEntryPoints(preference: UserDefaults.standard.object(forKey: AIFeatures.preferenceKey) as? Bool ?? true)
    }

    /// Whether the panel can show in this window. When Apple Intelligence isn't ready it shows why instead.
    static func isAvailable(_ browser: BrowserState) -> Bool {
        isOffered && !browser.isIncognito && !UITestMode.isActive
    }

    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Settings › Sidebar text size, as for the rest of Boaz's chrome (`ChromeType`).
    @AppStorage(Preferences.sidebarTextSizeKey) private var textSize = SidebarStyle.defaultTextSize
    /// Page Memory's switch, so the memory-off note follows it while the panel is open.
    @AppStorage(PageMemoryPolicy.enabledKey) private var memoryEnabled = PageMemoryPolicy.defaultEnabled
    @State private var status = AIFeatures.status
    @State private var draft = ""
    /// Each space's question in flight, so closing the panel or moving to another space stops them.
    @State private var asks: [String: (conversation: AskConversation, task: Task<Void, Never>)] = [:]
    @FocusState private var inputFocused: Bool

    private var type: ChromeType { ChromeType(base: textSize) }
    private var caption: Font { .system(size: max(textSize - 4, 11)) }

    var body: some View {
        let tint = SpaceStyle(browser.currentSpace, scheme: scheme).tint
        let conversation = status == .available ? browser.askConversation() : nil
        VStack(spacing: 0) {
            header(conversation)
            Divider().opacity(0.5)
            if let conversation {
                transcript(conversation, tint: tint)
                Divider().opacity(0.5)
                composer(conversation, tint: tint)
            } else if status != .available {
                AIStatusView(status: status) { status = AIFeatures.status }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Space", systemImage: "sparkles",
                                       description: Text("Ask Boaz answers about a space's tabs. Make a space first."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .webCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask Boaz")
        .accessibilityIdentifier("panel.askBoaz")
        .task {
            browser.askConversation()?.prewarm()
            await focusInput()
        }
        // `SystemLanguageModel` is observable, so Apple Intelligence going away while the panel is open shows why.
        .onChange(of: AIFeatures.status, initial: true) { status = AIFeatures.status }
        // The person moved on: another space's question opens nothing and is dropped.
        .onChange(of: browser.spaceID) {
            stopAsks { $0 != browser.spaceID }
            browser.askConversation()?.prewarm()
        }
        .onDisappear { stopAsks { _ in true } }
    }

    // MARK: Parts

    private func header(_ conversation: AskConversation?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Ask Boaz").font(type.spaceTitle)
                if let space = browser.currentSpace {
                    Text(space.title).font(caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                withMotion(.standard) { conversation?.reset() }
                draft = ""
                inputFocused = true
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .help("New Chat")
            .accessibilityLabel("New Chat")
            .disabled(conversation.map { $0.turns.isEmpty || $0.isAnswering } ?? true)
            Button { browser.toggleAskPanel() } label: {
                Image(systemName: "xmark")
            }
            .help(model.keyBindings.hint("Close", .askBoaz))
            .accessibilityLabel("Close Ask Boaz")
        }
        .font(.system(size: type.scaled(13), weight: .medium))
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func transcript(_ conversation: AskConversation, tint: Color) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a LazyVStack of turns this uneven in height, scrolled to the bottom as a turn is added,
                // re-placed its rows forever (100% CPU, the window hung). A chat's turns are few; measure them all.
                VStack(alignment: .leading, spacing: 16) {
                    if conversation.turns.isEmpty {
                        Text("Find a tab or a page you read, or ask about them, like “the tab where I looked up flights to Milan”.")
                            .font(type.commandRow).foregroundStyle(.secondary)
                    }
                    if let notice = conversation.notice {
                        Text(notice).font(caption).foregroundStyle(.secondary)
                    }
                    ForEach(conversation.turns) { turn in
                        TurnView(turn: turn, answering: conversation.isAnswering && turn.id == conversation.turns.last?.id,
                                 tint: tint, type: type, caption: caption, canRetry: !conversation.isAnswering) {
                            conversation.open($0)
                        } retry: {
                            if let question = conversation.retry(turn) { send(question, conversation) }
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(14)
            }
            .onChange(of: conversation.turns.count) { scrollDown(proxy) }
            .onChange(of: conversation.isAnswering) { scrollDown(proxy) }
            .onAppear { proxy.scrollTo(Self.bottom, anchor: .bottom) }
        }
    }

    private func composer(_ conversation: AskConversation, tint: Color) -> some View {
        let canSend = !conversation.isAnswering && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about your tabs and pages", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(type.commandRow)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    // Return sends; ⇧Return starts a new line.
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        // Return first commits what an input method is composing.
                        if let editor = browser.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                            return .ignored
                        }
                        if press.modifiers.contains(.shift) {
                            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        } else {
                            send(conversation)
                        }
                        return .handled
                    }
                    .onSubmit { send(conversation) }
                    .onKeyPress(.escape) {
                        focusPage()
                        return .handled
                    }
                    .accessibilityIdentifier("control.askBoaz.field")
                Button { send(conversation) } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: type.scaled(18)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? AnyShapeStyle(tint) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                .disabled(!canSend)
                .help("Send")
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: Radius.row, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if !memoryEnabled || !PageMemoryCapture.shared.isEnabled {
                    Text(AskToolOutput.memoryOff)
                }
                Text("Runs on your Mac with Apple Intelligence.")
            }
            .font(caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
        }
        .padding(10)
    }

    // MARK: Actions

    private static let bottom = "bottom"

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
    }

    private func send(_ conversation: AskConversation) {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !conversation.isAnswering else { return }
        draft = ""
        send(question, conversation)
    }

    private func send(_ question: String, _ conversation: AskConversation) {
        let spaceID = conversation.spaceID
        let task = Task {
            _ = await conversation.ask(question, from: .panel)
            asks[spaceID] = nil
        }
        asks[spaceID] = (conversation, task)
    }

    private func stopAsks(where matches: (String) -> Bool) {
        for (spaceID, ask) in asks where matches(spaceID) {
            ask.task.cancel()
            ask.conversation.cancel()
            asks[spaceID] = nil
        }
    }

    /// While the page is first responder, SwiftUI can report the field focused and keys still go to the page; so the
    /// page gives the keyboard up and the field is asked until a field editor has it (as the command bar does).
    private func focusInput() async {
        for _ in 0..<10 {
            if inputFocused, let editor = browser.window?.firstResponder as? NSTextView, editor.isFieldEditor { return }
            if inputFocused {
                inputFocused = false
            } else {
                browser.window?.makeFirstResponder(nil)
                inputFocused = true
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    /// Escape: back to the page, panel left open.
    private func focusPage() {
        inputFocused = false
        #if BOAZ_CHROMIUM
        if let page = browser.activeEnginePage?.adapter as? ChromiumEnginePageAdapter, let view = try? page.nativeView() {
            browser.window?.makeFirstResponder(view)
            return
        }
        #endif
        browser.window?.makeFirstResponder(nil)
    }
}

/// One exchange: the question in a tinted bubble, the answer as plain text, and the tabs and pages it opened or
/// named as chips that open them again.
private struct TurnView: View {
    let turn: AskConversation.Turn
    let answering: Bool
    let tint: Color
    let type: ChromeType
    let caption: Font
    let canRetry: Bool
    let open: (AskConversation.Chip) -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 40)
                Text(turn.question)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(tint.opacity(0.16), in: .rect(cornerRadius: Radius.card, style: .continuous))
            }
            if turn.stopped {
                HStack(spacing: 8) {
                    Text("Stopped when you switched spaces.").foregroundStyle(.secondary)
                    Button("Retry", action: retry)
                        .buttonStyle(.link)
                        .disabled(!canRetry)
                }
            } else if let error = turn.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red.opacity(0.85))
            } else if !turn.answer.isEmpty {
                Text(turn.renderedAnswer).textSelection(.enabled)
            } else if answering {
                HStack(spacing: 8) {
                    DelayedProgressView(isLoading: true).controlSize(.small)
                    Text("Looking through your tabs and pages…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if turn.chips.isEmpty {
                Text("Nothing matched in your tabs or pages.").foregroundStyle(.secondary)
            }
            ForEach(turn.chips) { chip in
                Button { open(chip) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: chip.id.hasPrefix("P") ? "doc.text.magnifyingglass" : "square.on.square")
                            .foregroundStyle(tint)
                        Text(chip.opened ? "Opened · \(chip.title)" : chip.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let place = chip.place {
                            Text(place).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        }
                    }
                    .font(caption)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(tint.opacity(0.12), in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(chip.place.map { "\(chip.title) · \($0)" } ?? chip.title)
            }
        }
        .font(type.commandRow)
        .fixedSize(horizontal: false, vertical: true)
    }
}
