import BoazKit
import SwiftUI
import UniformTypeIdentifiers

/// Archive (closed and auto-archived tabs) and History, grouped by day.
struct LibrarySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var query = ""
    @State private var archive: [ArchiveItem] = []
    /// The archive search's results, from the whole archive: `archive` holds only the newest entries.
    @State private var archiveMatches: (query: String, items: [ArchiveItem])?
    @State private var history: [HistoryVisit] = []
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                if tab == 0 {
                    ForEach(grouped(filteredArchive, by: \.archivedAt), id: \.day) { group in
                        Section(dayLabel(group.day)) {
                            ForEach(group.items) { item in
                                Row(title: item.title, url: item.url,
                                    detail: item.reason == "autoArchived" ? "Archived" : "Closed") { model.restore(item) }
                                    .swipeActions {
                                        Button("Delete", systemImage: "trash", role: .destructive) {
                                            try? model.store?.removeFromArchive(item.id)
                                            archiveMatches?.items.removeAll { $0.id == item.id }
                                            reloadArchive()
                                        }
                                    }
                            }
                        }
                    }
                } else {
                    ForEach(grouped(history, by: \.visitedAt), id: \.day) { group in
                        Section(dayLabel(group.day)) {
                            ForEach(group.items) { visit in
                                Row(title: visit.title, url: visit.url,
                                    detail: visit.visitedAt.formatted(date: .omitted, time: .shortened)) {
                                    model.openAfterSheet(visit.url, title: visit.title)
                                }
                                .contextMenu {
                                    Button("Open", systemImage: "arrow.up.right.square") {
                                        model.openAfterSheet(visit.url, title: visit.title)
                                    }
                                    Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = visit.url }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if !query.isEmpty, (tab == 0 ? filteredArchive.isEmpty : history.isEmpty) {
                    ContentUnavailableView.search(text: query)
                } else if (tab == 0 ? archive.isEmpty : history.isEmpty) {
                    ContentUnavailableView(tab == 0 ? "No Archived Tabs" : "No History",
                                           systemImage: tab == 0 ? "archivebox" : "clock",
                                           description: Text(tab == 0 ? "Closed and inactive tabs appear here." : "Pages you visit appear here."))
                }
            }
            .searchable(text: $query)
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Library", selection: $tab) {
                        Text("Archive").tag(0)
                        Text("History").tag(1)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button(tab == 0 ? "Clear Archive" : "Clear History", role: .destructive) { confirmClear = true }
                        // History is filtered by the search, so only an unfiltered empty list proves there's nothing to clear.
                        .disabled(tab == 0 ? archive.isEmpty : (query.isEmpty && history.isEmpty))
                        .confirmationDialog(tab == 0 ? "Clear the whole Archive?" : "Clear all history?",
                                            isPresented: $confirmClear, titleVisibility: .visible) {
                            Button(tab == 0 ? "Clear Archive" : "Clear History", role: .destructive) {
                                if tab == 0 {
                                    try? model.store?.clearArchive()
                                    archiveMatches = nil
                                    reloadArchive()
                                } else {
                                    try? model.store?.clearHistory()
                                    history = []
                                }
                            }
                        } message: {
                            Text("This can't be undone.")
                        }
                }
            }
        }
        .onAppear(perform: reloadArchive)
        .task(id: query) { await search() }
    }

    /// Until the search for the current text lands, the newest entries that match it.
    private var filteredArchive: [ArchiveItem] {
        if query.isEmpty { return archive }
        if let archiveMatches, archiveMatches.query == query { return archiveMatches.items }
        return archive.filter { $0.matches(query) }
    }

    private func reloadArchive() {
        archive = (try? model.store?.archivedItems()) ?? []
    }

    /// History and the archive are searched in the database, once typing pauses.
    private func search() async {
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, let store = model.store,
              let found = try? await store.history(matching: query), !Task.isCancelled else { return }
        history = found
        let searched = query
        guard !searched.isEmpty, let matches = try? await store.archivedItems(matching: searched), !Task.isCancelled
        else { return }
        archiveMatches = (searched, matches)
    }

    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        // The archive keeps entries for good, so older days name their year.
        let date = Date.FormatStyle.dateTime.weekday(.wide).month().day()
        return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? date : date.year())
    }

    private func grouped<T: Identifiable>(_ items: [T], by date: KeyPath<T, Date>) -> [(day: Date, items: [T])] {
        let calendar = Calendar.current
        var groups: [(day: Date, items: [T])] = []
        for item in items {
            let day = calendar.startOfDay(for: item[keyPath: date])
            if groups.last?.day == day { groups[groups.count - 1].items.append(item) } else { groups.append((day, [item])) }
        }
        return groups
    }
}

private struct Row: View {
    let title: String?
    let url: URL
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Monogram(url: url, tint: Theme.brand, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title ?? url.host() ?? url.absoluteString).lineLimit(1)
                    Text(url.host() ?? "").font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Text(detail).font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
        .foregroundStyle(.primary)
    }
}

struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isDuoCover) private var isDuoCover
    @AppStorage(Preferences.duoCoverBackButtonKey) private var showDuoCoverBackButton = false
    @AppStorage(Preferences.archiveAfterKey) private var archiveAfter = ArchiveInterval.week.rawValue
    @AppStorage(Preferences.searchEngineKey) private var searchEngine = SearchEngine.duckDuckGo.rawValue
    @AppStorage(Preferences.searchSuggestionsKey) private var searchSuggestions = true
    @AppStorage("blockTrackers") private var blockTrackers = true
    @AppStorage("hideCookieBanners") private var hideCookieBanners = true
    @AppStorage(Preferences.tintWithSiteColorsKey) private var tintWithSiteColors = true

    var body: some View {
        NavigationStack {
            Form {
                #if DEFAULT_BROWSER
                DefaultBrowserSection()
                #endif
                Section {
                    Picker("Archive Inactive Tabs After", selection: $archiveAfter) {
                        ForEach(ArchiveInterval.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                } footer: {
                    Text("Tabs you haven't opened in this long move to the Archive. Pinned tabs and favorites stay put.")
                }
                Section {
                    Picker("Search Engine", selection: $searchEngine) {
                        ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                    }
                    Toggle("Search Engine Suggestions", isOn: $searchSuggestions)
                } header: {
                    Text("Search")
                } footer: {
                    Text("As you type, what you've typed so far is sent to your search engine to suggest searches. Never in Incognito, and never for web addresses.")
                }
                Section {
                    Toggle("Block Ads and Trackers", isOn: $blockTrackers)
                    Toggle("Hide Cookie Banners", isOn: $hideCookieBanners)
                } header: {
                    Text("Content")
                } footer: {
                    Text("Boaz blocks known ad and tracking requests. It declines non-essential cookies on cookie banners where the site allows it, and hides the other banners. Turn either off if a site breaks.")
                }
                Section {
                    SuiteThemeSettingsRow()
                    Toggle("Tint Chrome with Site Colors", isOn: $tintWithSiteColors)
                        .accessibilityIdentifier("boaz.tintSiteChrome")
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Site colors tint the area around the page. App Theme colors Boaz’s controls, not the site itself.")
                }
                if isDuoCover {
                    Section {
                        Toggle("Show Back Arrow", isOn: $showDuoCoverBackButton)
                            .accessibilityIdentifier("boaz.duoCoverBack.toggle")
                    } header: {
                        Text("Duo Cover Screen")
                    } footer: {
                        Text("Adds a Back arrow below the battery circle while your iPhone Duo is folded.")
                    }
                }
                Section {
                    NavigationLink { PasswordsSettings(signedOutOfICloud: model.sync?.status == .signedOut) } label: { Label("Passwords", systemImage: "key") }
                }
                AISettingsSection()
                PhonePageMemorySection()
                SyncSettingsSection()
                AppIconPicker()
                AboutSection { url in
                    model.openAfterSheet(url, title: nil)
                    dismiss()
                }
            }
            .navigationTitle("Settings")
            // An inline title stays small; at accessibility sizes the large one grows with the rows.
            .navigationBarTitleDisplayMode(dynamicTypeSize.isAccessibilitySize ? .large : .inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }.accessibilityIdentifier("boaz.settings.close")
                }
            }
        }
    }
}

/// Remember Pages I Read: summaries of pages read here, for Ask on every device, and Forget for them. Shown where the
/// Mac shows its Page Memory section: while AI features show on a device that runs Apple Intelligence. No Spaces,
/// retention or site list here; the Mac applies its own when it receives them.
private struct PhonePageMemorySection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AIFeatures.preferenceKey) private var showAIFeatures = true
    @AppStorage(PageMemoryPolicy.enabledKey) private var enabled = PageMemoryPolicy.defaultEnabled
    @State private var count = 0
    @State private var total = 0
    @State private var confirmForget = false
    @State private var confirmForgetAll = false

    var body: some View {
        if showAIFeatures, AIFeatures.status != .unsupportedDevice {
            Section {
                Toggle("Remember Pages I Read", isOn: $enabled)
                Button("Forget Pages Read on This iPhone…", role: .destructive) { confirmForget = true }
                    .disabled(count == 0)
                    .badge(count)
                    .confirmationDialog("Forget pages read on this iPhone?", isPresented: $confirmForget,
                                        titleVisibility: .visible) {
                        Button("Forget Pages", role: .destructive) {
                            Task {
                                await model.pageSummaries.forget()
                                await reload()
                            }
                        }
                    } message: {
                        Text("Their summaries are deleted here, in iCloud and on your other devices. This can't be undone.")
                    }
                Button("Forget All Pages…", role: .destructive) { confirmForgetAll = true }
                    .disabled(total == 0)
                    .confirmationDialog("Forget all pages?", isPresented: $confirmForgetAll, titleVisibility: .visible) {
                        Button("Forget All Pages", role: .destructive) {
                            Task {
                                await model.pageSummaries.forgetAll()
                                await reload()
                            }
                        }
                    } message: {
                        Text("Every page summary, wherever it was read, is deleted here, in iCloud and on your other devices. This can't be undone.")
                    }
            } header: {
                Text("Page Memory")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Boaz keeps a short summary of each page you read here. Summaries sync both ways through your iCloud, encrypted, so Ask on every one of your devices finds the pages read on all of them. They're deleted everywhere after 90 days. Never Incognito tabs, and never the page itself. Summaries already kept stay until you forget them or they expire, even after you turn this off.")
                    if model.sync?.refusesPageSummaries == true {
                        Text("iCloud isn't ready for summaries yet; they'll sync to your other devices later.")
                    }
                }
            }
            .task {
                await reload()
                // Summaries written or forgotten while Settings stays open.
                for await _ in NotificationCenter.default.notifications(named: PhonePageMemoryCapture.didChange) {
                    await reload()
                }
            }
        }
    }

    private func reload() async {
        count = await model.pageSummaries.count()
        total = await model.pageSummaries.totalCount()
    }
}

/// iCloud sync status and Sync Now; a sync folder is offered only while iCloud can't sync on this iPhone.
private struct SyncSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var picking = false
    @State private var pickError: String?

    var body: some View {
        if let sync = model.sync {
            Section {
                SyncStatusLabel(status: sync.status)
                if ICloudSignIn.needsSignIn(sync.status) {
                    Button("Sign In to iCloud") { if let url = ICloudSignIn.settingsURL { openURL(url) } }
                } else {
                    Button("Sync Now") { Task { await sync.syncNow(userInitiated: true) } }
                        .disabled(sync.status == .syncing || !sync.canSyncNow)
                }
                if sync.offersFolder {
                    LabeledContent("Sync Folder", value: sync.folderURL?.lastPathComponent ?? "None")
                    Button(sync.folderURL == nil ? "Sync Through a Folder…" : "Change Folder…") { picking = true }
                    if let pickError { Text(pickError).font(.footnote).foregroundStyle(Theme.textSecondary) }
                }
            } header: {
                Text("iCloud Sync")
            } footer: {
                Text(sync.offersFolder
                     ? "Until iCloud is available, you can sync through a folder your Mac can reach too, like iCloud Drive › Boaz."
                     : "Spaces, pins, tabs and the Archive sync through your iCloud account. History and private tabs stay on this iPhone.")
            }
            .syncFolderImporter(isPresented: $picking, sync: sync, message: $pickError)
        }
    }
}

