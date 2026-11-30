import BoazKit
import SwiftUI

/// Settings › General › Page Memory: opt in to remembering the pages you read, how long they're kept, sites never
/// remembered, and forgetting them. Shown only while "Show AI features" is on.
struct PageMemorySettingsSection: View {
    @Environment(MacModel.self) private var model
    @AppStorage(AIFeatures.preferenceKey) private var showAIFeatures = true
    @AppStorage(PageMemoryPolicy.enabledKey) private var enabled = PageMemoryPolicy.defaultEnabled
    @AppStorage(PageMemoryPolicy.retentionDaysKey) private var retentionDays = PageMemoryPolicy.defaultRetentionDays
    @State private var excludedHosts = PageMemoryCapture.excludedHosts
    @State private var newHost = ""
    @State private var count = 0
    @State private var iPhoneCount = 0
    @State private var confirmForgetAll = false

    var body: some View {
        if showAIFeatures, AIFeatures.status != .unsupportedDevice {
            Section {
                Toggle("Remember Pages I Read", isOn: $enabled)
                Picker("Keep Pages For", selection: $retentionDays) {
                    Text("30 Days").tag(30)
                    Text("90 Days").tag(90)
                    Text("1 Year").tag(365)
                }
                LabeledContent("Never Remember") {
                    HStack {
                        TextField("example.com", text: $newHost)
                            .labelsHidden()
                            .frame(width: 180)
                            .onSubmit(addHost)
                        Button("Add", action: addHost).disabled(host(newHost) == nil)
                    }
                }
                ForEach(excludedHosts, id: \.self) { host in
                    LabeledContent(host) {
                        Button("Remove") { excludedHosts.removeAll { $0 == host }; saveHosts() }
                    }
                }
                LabeledContent {
                    HStack {
                        Menu("Forget Pages From…") {
                            ForEach(model.sidebar.spaces) { space in
                                Button(space.title) {
                                    let forgetting = PageMemoryCapture.shared.forget(spaceID: space.id)
                                    Task {
                                        await forgetting?.value
                                        await reload()
                                    }
                                }
                            }
                            if iPhoneCount > 0 {
                                Divider()
                                Button("Pages Read on iPhone") {
                                    Task {
                                        await PageMemoryCapture.shared.forgetIPhonePages()
                                        await reload()
                                    }
                                }
                            }
                        }
                        .fixedSize()
                        Button("Forget All Pages…", role: .destructive) { confirmForgetAll = true }
                    }
                } label: {
                    Text("^[\(count) page](inflect: true) remembered")
                }
                .confirmationDialog("Forget all remembered pages?", isPresented: $confirmForgetAll,
                                    titleVisibility: .visible) {
                    Button("Forget All Pages", role: .destructive) {
                        Task {
                            await PageMemoryCapture.shared.forgetAll()
                            await reload()
                        }
                    }
                } message: {
                    Text("This also forgets pages read on your iPhone. This can't be undone.")
                }
            } header: {
                Text("Page Memory")
            } footer: {
                Text("Boaz keeps the text of pages you read on this Mac, so you can find them by meaning and ask about them. A page you stay on for 4 seconds also keeps a summary of each state it shows, like a price that changes. Never in Incognito windows, and never synced. Summaries of pages you read on your iPhone come here through iCloud and are kept for up to 90 days. Pages already remembered stay until you forget them or they expire, even after you turn this off.")
                    .foregroundStyle(.secondary)
            }
            .task {
                await reload()
                // Pages remembered or forgotten while Settings stays open.
                for await _ in NotificationCenter.default.notifications(named: PageMemoryCapture.didChange) {
                    await reload()
                }
            }
            .onChange(of: retentionDays) { PageMemoryCapture.shared.purge() }
            .onChange(of: enabled) { if enabled { Task { await PageMemoryCapture.shared.ingest() } } }
        }
    }

    private func reload() async {
        count = await PageMemoryCapture.shared.count()
        iPhoneCount = await PageMemoryCapture.shared.iPhoneCount()
    }

    /// The host typed, as "bank.com" from "https://www.bank.com/login" too.
    private func host(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)")
        guard let host = url?.host(percentEncoded: false), host.contains(".") else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func addHost() {
        guard let host = host(newHost) else { return }
        if !excludedHosts.contains(host) { excludedHosts.append(host) }
        newHost = ""
        saveHosts()
        PageMemoryCapture.shared.forgetPages(onHost: host)
    }

    private func saveHosts() {
        UserDefaults.standard.set(excludedHosts, forKey: PageMemoryPolicy.excludedHostsKey)
    }
}
