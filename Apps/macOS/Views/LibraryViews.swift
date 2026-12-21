import AppKit
import BoazKit
import SwiftUI
import UniformTypeIdentifiers

/// Closed and auto-archived tabs by day, searchable; double-click or Restore reopens one. Embeddable: shared by
/// the standalone `ArchiveWindow` (⌥⌘A) and the Library panel's Archive pane.
struct ArchiveListView: View {
    @Environment(MacModel.self) private var model
    @Binding var query: String
    /// Kept in sync with `items` so a host (the Archive window's toolbar) can disable "Clear Archive" without
    /// reaching into this view's own state.
    @Binding var isEmpty: Bool
    @State private var items: [ArchiveItem] = []
    /// The search's results, from the whole archive: `items` holds only the newest entries.
    @State private var matches: (query: String, items: [ArchiveItem])?
    @State private var selection: ArchiveItem.ID?
    /// Called after a restore, e.g. so a popover host can dismiss itself.
    var onRestore: ((ArchiveItem) -> Void)?

    init(query: Binding<String>, isEmpty: Binding<Bool>, onRestore: ((ArchiveItem) -> Void)? = nil) {
        _query = query
        _isEmpty = isEmpty
        self.onRestore = onRestore
    }

    var body: some View {
        // Until the search for the current text lands, the newest entries that match it.
        let filtered = query.isEmpty ? items
            : matches.flatMap { $0.query == query ? $0.items : nil } ?? items.filter { $0.matches(query) }
        let days = Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.archivedAt) }
            .sorted { $0.key > $1.key }
        List(selection: $selection) {
            ForEach(days, id: \.key) { day, entries in
                Section(dayTitle(day)) {
                    ForEach(entries) { item in
                        HStack(spacing: 10) {
                            SiteMonogram(url: item.url, tint: Theme.brand, size: 20).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title ?? item.url.host() ?? item.url.absoluteString).lineLimit(1)
                                Text(item.url.host() ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.archivedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Restore") { restore(item) }.buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                        .tag(item.id)
                        .contextMenu {
                            Button("Restore") { restore(item) }
                            Button("Delete", role: .destructive) {
                                try? model.store?.removeFromArchive(item.id)
                                matches?.items.removeAll { $0.id == item.id }
                                reload()
                            }
                        }
                    }
                }
            }
        }
        .accessibilityLabel("Archive")
        .contextMenu(forSelectionType: ArchiveItem.ID.self) { _ in } primaryAction: { ids in
            for id in ids { if let item = filtered.first(where: { $0.id == id }) { restore(item) } }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("No Archived Tabs", systemImage: "archivebox",
                                       description: Text("Closed and inactive tabs appear here."))
            }
        }
        .task(id: model.sidebar) {
            reload()
            await search()
        }
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            await search()
        }
    }

    private func reload() {
        items = (try? model.store?.archivedItems()) ?? []
        isEmpty = items.isEmpty
    }

    /// Searches the whole archive in the database, off the main thread.
    private func search() async {
        let searched = query
        guard !searched.isEmpty else { matches = nil; return }
        guard !Task.isCancelled, let store = model.store,
              let found = try? await store.archivedItems(matching: searched), !Task.isCancelled, searched == query
        else { return }
        matches = (searched, found)
    }

    private func restore(_ item: ArchiveItem) {
        guard let tab = model.restore(item) else { return }
        if let browser = model.lastActiveBrowser {
            browser.activate(tab)
            browser.window?.makeKeyAndOrderFront(nil)
        }
        reload()
        onRestore?(item)
    }
}

/// Archive window (⌥⌘A): `ArchiveListView` with the window's own search field and "Clear Archive" toolbar button.
struct ArchiveWindow: View {
    @Environment(MacModel.self) private var model
    @State private var query = ""
    @State private var isEmpty = true
    @State private var confirmClear = false
    /// Bumped by Clear Archive, so the list starts over from the (now empty) archive.
    @State private var clears = 0

    var body: some View {
        ArchiveListView(query: $query, isEmpty: $isEmpty)
            .id(clears)
            .searchable(text: $query, prompt: "Search Archive")
            .toolbar {
                Button("Clear Archive", systemImage: "trash") { confirmClear = true }
                    .disabled(isEmpty)
                    .confirmationDialog("Clear the Archive?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Clear Archive", role: .destructive) {
                            try? model.store?.clearArchive()
                            clears += 1
                        }
                    } message: {
                        Text("This can't be undone.")
                    }
            }
            .navigationTitle("Archive")
    }
}

/// History window (⌘Y): visits by day, searchable; double-click or Open reopens one as a tab. The store keeps
/// no per-visit delete, so clearing is all-or-nothing.
struct HistoryWindow: View {
    @Environment(MacModel.self) private var model
    @State private var visits: [HistoryVisit] = []
    /// The search `visits` answers; nil until the first lookup lands, so the window never claims "No History" early.
    @State private var answered: String?
    @State private var query = ""
    @State private var selection: HistoryVisit.ID?
    @State private var confirmClear = false

    var body: some View {
        // Until the search for the current text lands, the visits already shown that match it.
        let shown = answered == query || query.isEmpty ? visits : visits.filter { $0.matches(query) }
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.visitedAt) }
            .sorted { $0.key > $1.key }
        List(selection: $selection) {
            ForEach(days, id: \.key) { day, entries in
                Section(dayTitle(day)) {
                    ForEach(entries) { visit in
                        HStack(spacing: 10) {
                            SiteMonogram(url: visit.url, tint: Theme.brand, size: 20).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(visit.title ?? visit.url.host() ?? visit.url.absoluteString).lineLimit(1)
                                Text(visit.url.host() ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(visit.visitedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(visit.id)
                        .contextMenu {
                            Button("Open") { model.openInMainWindow(visit.url, title: visit.title) }
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(visit.url.absoluteString, forType: .string)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityLabel("History")
        .contextMenu(forSelectionType: HistoryVisit.ID.self) { _ in } primaryAction: { ids in
            for id in ids { if let visit = shown.first(where: { $0.id == id }) { model.openInMainWindow(visit.url, title: visit.title) } }
        }
        .overlay {
            if shown.isEmpty, answered == query {
                ContentUnavailableView(query.isEmpty ? "No History" : "No Results", systemImage: "clock",
                                       description: Text(query.isEmpty ? "Pages you visit appear here." : "Try another search."))
            }
        }
        .searchable(text: $query, prompt: "Search history")
        .toolbar {
            Button("Clear History", systemImage: "trash") { confirmClear = true }
                .disabled(visits.isEmpty && query.isEmpty)
                .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear History", role: .destructive) { try? model.store?.clearHistory(); visits = [] }
                } message: {
                    Text("This can't be undone.")
                }
        }
        .navigationTitle("History")
        .task(id: search) {
            guard let search, let store = model.store else { return }
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            // Follows the database rather than the page: a visit is written after the navigation that records it.
            do {
                for try await found in store.historyUpdates(matching: search, limit: 1000) {
                    visits = found
                    answered = search
                }
            } catch {}
        }
    }

    /// The text to search history for, in the database off the main thread; nil until the library is open.
    private var search: String? { model.sidebar.spaces.isEmpty ? nil : query }
}

/// A calendar day's section title. Relative formatting counts from now, so this morning read as "Yesterday"
/// late at night.
private func dayTitle(_ day: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(day) { return "Today" }
    if calendar.isDateInYesterday(day) { return "Yesterday" }
    // The archive keeps entries for good, so older days name their year.
    let date = Date.FormatStyle.dateTime.weekday(.wide).month().day()
    return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? date : date.year())
}

/// Boaz ▸ Settings: same preferences as iOS, plus keyboard shortcut overrides. The App Store build shows the panes in
/// SwiftUI's Settings scene; the DMG shows them in `ChromiumSettingsWindow`.
enum MacSettingsPane: CaseIterable {
    case general, theme, privacy, accountsAndSync, passwords, sites, siteStyles, shortcuts

    static var allCases: [MacSettingsPane] {
        #if BOAZ_CHROMIUM
        // The DMG shows passwords in their own window, from the Passwords menu.
        [.general, .theme, .privacy, .accountsAndSync, .sites, .siteStyles, .shortcuts]
        #else
        [.general, .theme, .privacy, .accountsAndSync, .passwords, .sites, .siteStyles, .shortcuts]
        #endif
    }

    var title: String {
        switch self {
        case .general: "General"
        case .theme: "Theme"
        case .privacy: "Privacy"
        case .accountsAndSync: "Accounts & Sync"
        case .passwords: "Passwords"
        case .sites: "Sites"
        case .siteStyles: "Site Styles"
        case .shortcuts: "Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .theme: "paintpalette"
        case .privacy: "hand.raised"
        case .accountsAndSync: "person.crop.circle"
        case .passwords: "key"
        case .sites: "arrow.triangle.branch"
        case .siteStyles: "paintbrush"
        case .shortcuts: "keyboard"
        }
    }
}

struct MacSettingsView: View {
    var body: some View {
        TabView {
            ForEach(MacSettingsPane.allCases, id: \.self) { pane in
                MacSettingsPaneView(pane: pane).tabItem { Label(pane.title, systemImage: pane.symbol) }
            }
        }
    }
}

struct MacSettingsPaneView: View {
    let pane: MacSettingsPane

    /// The screen's usable height less the window's title bar and toolbar, with a margin.
    static var maxHeight: CGFloat { min(760, (NSScreen.main?.visibleFrame.height ?? 900) - 160) }

    var body: some View {
        Group {
            switch pane {
            case .general: GeneralSettings()
            case .theme: ThemeSettings()
            case .privacy: PrivacySettings()
            case .accountsAndSync: AccountsSyncSettings()
            case .passwords: PasswordsSettings(signedOutOfICloud: MacModel.shared.sync?.status == .signedOut).frame(minHeight: 460)
            case .sites: SiteRulesSettings()
            case .siteStyles: SiteStylesSettings()
            case .shortcuts: ShortcutsSettings()
            }
        }
        // System colors throughout: overriding the hierarchical styles here also tinted every button's bezel and the
        // row separators, which turned buttons into white text on light grey.
        .frame(width: 640)
        // A tall pane scrolls instead of growing the window past the bottom of the screen.
        .frame(maxHeight: Self.maxHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.settings.\(pane)")
    }
}

private struct GeneralSettings: View {
    @Environment(MacModel.self) private var model
    @AppStorage(Preferences.archiveAfterKey) private var archiveAfter = ArchiveInterval.week.rawValue
    @AppStorage(Preferences.searchEngineKey) private var searchEngine = SearchEngine.duckDuckGo.rawValue
    @AppStorage(PictureInPicture.whenLeavingKey) private var pictureInPictureWhenLeaving = true

    var body: some View {
        ScrollViewReader { proxy in
            Form {
            Section {
                DefaultBrowserRow()
                Picker("Archive Inactive Tabs After", selection: $archiveAfter) {
                    ForEach(ArchiveInterval.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Search Engine", selection: $searchEngine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                if PictureInPicture.isSupported {
                    Toggle(isOn: $pictureInPictureWhenLeaving) {
                        Text("Picture in Picture when you leave a video")
                        Text("A playing video floats when you switch tabs or spaces, or its window is hidden, and comes back when you return.")
                    }
                }
            }
            #if BOAZ_CHROMIUM
            ChromiumAutomationSettings()
            BoazCLISettings()
            #endif
            AISettingsSection()
            PageMemorySettingsSection()
            AboutSection { model.openInMainWindow($0) }
        }
        .formStyle(.grouped)
        .onChange(of: archiveAfter) { model.archiveStaleTabs() }
        .task {
            if UserDefaults.standard.bool(forKey: "BoazUITest"), UserDefaults.standard.bool(forKey: "BoazHebrewUIProof") {
                try? await Task.sleep(for: .milliseconds(450))
                proxy.scrollTo("hebrew-settings-qa-row", anchor: .center)
            }
        }
        }
    }
}

private struct DefaultBrowserRow: View {
    @State private var current = DefaultBrowser.current()
    @State private var message: String?
    @State private var requesting = false

    var body: some View {
        LabeledContent("Default Browser") {
            if current.isBoaz {
                Text("Boaz is your default browser")
            } else {
                Button("Set as Default Browser") {
                    guard !requesting else { return }
                    requesting = true
                    message = nil
                    Task {
                        defer {
                            current = DefaultBrowser.current()
                            requesting = false
                        }
                        do {
                            try await DefaultBrowser.makeBoazDefault()
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
                .disabled(requesting)
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
    }

    private func refresh() {
        current = DefaultBrowser.current()
        if current.isBoaz { message = nil }
    }
}

private struct PrivacySettings: View {
    @AppStorage(Preferences.blockTrackersKey) private var blockTrackers = true

    var body: some View {
        Form {
            Section {
                Toggle("Block Ads and Trackers", isOn: $blockTrackers)
                Text("Applies to pages opened after you change it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SiteRulesSettings: View {
    @Environment(MacModel.self) private var model
    @State private var newSite = ""
    @State private var newSpaceID: String?

    private var rules: [SpaceRoute] { model.spaceRoutes }

    var body: some View {
        Form {
            Section {
                Text("Links to these sites open in their space: from other apps, the command bar and new tabs. If "
                     + "more than one rule fits a link, the one higher in the list wins.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.sync?.refusesSpaceRoutes == true {
                    Text("Site rules stay on this Mac for now. They'll reach your other Macs after an update.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if rules.isEmpty {
                    Text("No site rules yet. Right-click a tab and choose Always Open in This Space, or add one below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    SiteRuleRow(rule: rule, index: index, count: rules.count, rules: rules)
                }
            }
            Section {
                HStack {
                    TextField("Site", text: $newSite, prompt: Text("github.com"))
                        .accessibilityLabel("Site")
                        .onSubmit(addRule)
                    Picker("Space", selection: $newSpaceID) {
                        ForEach(model.sidebar.spaces) { space in Text(space.title).tag(String?.some(space.id)) }
                    }
                    .labelsHidden()
                    Button("Add", action: addRule).disabled(parsed == nil || newSpace == nil)
                }
                if !newSite.isEmpty { Text(caption).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onAppear { newSpaceID = newSpaceID ?? model.sidebar.spaces.first?.id }
    }

    private var parsed: (host: String, pathPrefix: String?)? { SiteRuleInput.parse(newSite) }
    private var newSpace: Space? { model.space(newSpaceID) }

    private var caption: String {
        guard let parsed, let space = newSpace else { return "Enter a site like github.com" }
        let label = SiteRuleInput.label(parsed.host, parsed.pathPrefix)
        if let existing = rules.first(where: { $0.host == parsed.host && $0.pathPrefix == parsed.pathPrefix }),
           existing.spaceID != space.id {
            let current = model.space(existing.spaceID)?.title ?? "a deleted space"
            return "\(label) already opens in \(current). Adding moves it to \(space.title)."
        }
        return SiteRuleInput.caption(host: parsed.host, pathPrefix: parsed.pathPrefix, space: space.title)
    }

    private func addRule() {
        guard let parsed, let space = newSpace else { return }
        model.addRoute(host: parsed.host, pathPrefix: parsed.pathPrefix, to: space)
        newSite = ""
    }
}

/// One rule in Settings › Sites: drag to reorder, or Move Up / Move Down from its menu.
private struct SiteRuleRow: View {
    @Environment(MacModel.self) private var model
    let rule: SpaceRoute
    let index: Int
    let count: Int
    let rules: [SpaceRoute]

    private var space: Space? { model.space(rule.spaceID) }
    private var label: String { SiteRuleInput.label(rule.host, rule.pathPrefix) }

    var body: some View {
        LabeledContent {
            Picker("Space", selection: Binding(
                get: { rule.spaceID },
                set: { id in if let target = model.space(id) { model.repoint(rule, to: target) } })) {
                if space == nil { Text("Deleted space").tag(rule.spaceID) }
                ForEach(model.sidebar.spaces) { space in Text(space.title).tag(space.id) }
            }
            .labelsHidden()
            Button(role: .destructive) { model.removeRoute(rule) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete \(label)")
        } label: {
            Text(label).foregroundStyle(space == nil ? .secondary : .primary)
        }
        .contentShape(Rectangle())
        .draggable(rule.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != rule.id, let moved = rules.first(where: { $0.id == id }) else { return false }
            let from = rules.firstIndex(of: moved) ?? 0
            // Dropped on a row below it: it goes after that row, so dragging down one row works.
            model.moveRoute(moved, before: from < index ? rules[safe: index + 1] : rule)
            return true
        }
        .contextMenu {
            Button("Move Up") { model.moveRoute(rule, before: rules[safe: index - 1]) }.disabled(index == 0)
            Button("Move Down") { model.moveRoute(rule, before: rules[safe: index + 2]) }.disabled(index == count - 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(label) opens in \(space?.title ?? "a deleted space"), rule \(index + 1) of \(count)")
        .accessibilityActions {
            if index > 0 { Button("Move Up") { model.moveRoute(rule, before: rules[safe: index - 1]) } }
            if index < count - 1 { Button("Move Down") { model.moveRoute(rule, before: rules[safe: index + 2]) } }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Settings ▸ Accounts & Sync: iCloud sync, then which profiles have live folders.
private struct AccountsSyncSettings: View {
    @Environment(MacModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var syncMessage: String?

    var body: some View {
        Form {
            if let sync = model.sync {
                Section("iCloud Sync") {
                    LabeledContent {
                        if ICloudSignIn.needsSignIn(sync.status) {
                            Button("Sign In to iCloud…") { if let url = ICloudSignIn.settingsURL { openURL(url) } }
                        } else {
                            Button("Sync Now") { Task { await sync.syncNow(userInitiated: true) } }
                                .disabled(sync.status == .syncing || !sync.canSyncNow)
                        }
                    } label: {
                        SyncStatusLabel(status: sync.status)
                    }
                    if sync.offersFolder {
                        LabeledContent("Sync Folder", value: sync.folderURL?.path(percentEncoded: false) ?? "None")
                        Button(sync.folderURL == nil ? "Sync Through a Folder…" : "Change Folder…") {
                            Task { syncMessage = await sync.chooseFolder() }
                        }
                        if let syncMessage { Text(syncMessage).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(sync.offersFolder
                         ? "Until iCloud is available, you can sync through a folder your iPhone can reach too, like iCloud Drive › Boaz."
                         : "Spaces, pins, tabs and the Archive sync through your iCloud account. History and private tabs stay on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section("iCloud Sync") { Text("Sync starts once your library has loaded.") }
            }
            LiveFoldersSection()
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutsSettings: View {
    @Environment(MacModel.self) private var model
    @State private var message: String?
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Keyboard Shortcuts") {
                LabeledContent("Overrides", value: model.keyBindings.overrides.isEmpty
                               ? "Arc defaults" : "\(model.keyBindings.overrides.count) custom")
                HStack {
                    Button("Import Arc Shortcuts…", action: importArcShortcuts)
                    Button("Reset to Defaults") { confirmReset = true }
                        .disabled(model.keyBindings.overrides.isEmpty)
                        .confirmationDialog("Reset keyboard shortcuts?", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("Reset to Defaults", role: .destructive) { model.keyBindings.resetToDefaults() }
                        } message: {
                            Text("Your custom and imported shortcuts go back to Arc's defaults.")
                        }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    private func importArcShortcuts() {
        let panel = NSOpenPanel()
        panel.message = "Choose Arc's StorableKeyBindings.json (in ~/Library/Application Support/Arc)"
        panel.allowedContentTypes = [.json]
        panel.directoryURL = ReadOnlyFolder.realHome.appending(path: "Library/Application Support/Arc", directoryHint: .isDirectory)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try model.keyBindings.applyArcKeyBindings(fileURL: url)
            message = count == 0 ? "No custom Arc shortcuts found." : String(inflecting: "Applied ^[\(count) shortcut](inflect: true).")
        } catch {
            message = "Couldn't read shortcuts: \(error.localizedDescription)"
        }
    }
}

#if BOAZ_CHROMIUM
private struct BoazCLISettings: View {
    @State private var message: String?
    @State private var failed = false

    var body: some View {
        Section("Command Line") {
            Button("Install boaz Command") {
                do {
                    try BoazCLIInstaller.install()
                    failed = false
                    message = "Installed at ~/.local/bin/boaz."
                } catch {
                    failed = true
                    message = error.localizedDescription
                }
            }
            Text("Creates a link to this copy of Boaz in ~/.local/bin. Add that directory to your shell’s PATH, or run ~/.local/bin/boaz directly. Moving this app may require updating the link.")
                .font(.caption).foregroundStyle(.secondary)
            if let message {
                Text(message).font(.caption)
                    .foregroundStyle(failed ? Color.red : Color.secondary)
                    .accessibilityLabel(message)
            }
        }
    }
}
#endif
