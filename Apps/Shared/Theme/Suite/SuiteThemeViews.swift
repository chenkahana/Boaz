import SwiftUI

extension SuitePalette {
    var colorScheme: ColorScheme { scheme == .dark ? .dark : .light }

    // `valid` palettes guarantee these roles. Fallbacks are used only if an invalid model escapes validation.
    func ink(_ role: SuiteRole, _ contrast: ColorSchemeContrast) -> Color {
        color(role, increased: contrast == .increased)?.color ?? .primary
    }
}

extension SuiteRGB {
    var color: Color {
        Color(.sRGB, red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255)
    }
}

/// Matches inks to a known opaque chrome layer, never to pixels from a page or a translucent material.
struct SuiteChromeSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let palette: SuitePalette?
    let shape: S
    var role: SuiteRole = .surface
    var bordered = true

    @ViewBuilder func body(content: Content) -> some View {
        if let palette {
            content
                .foregroundStyle(palette.ink(.text, contrast), palette.ink(.muted, contrast))
                .background(shape.fill(palette.ink(role, contrast)))
                .overlay {
                    if bordered {
                        shape.strokeBorder(palette.ink(.outline, contrast), lineWidth: contrast == .increased ? 2 : 1)
                            .allowsHitTesting(false)
                    }
                }
                .environment(\.colorScheme, palette.colorScheme)
        } else {
            content
        }
    }
}

/// Entry point reused by iPhone's Appearance section and both real Mac settings hosts.
struct SuiteThemeSettingsRow: View {
    private var store: SuiteThemeStore { .shared }
    @State private var choosing = false

    private var currentName: String {
        if let preset = store.catalog?.presets.first(where: { "preset/\($0.id)" == store.selection }) { return preset.name }
        return store.preferences.custom.first(where: { $0.selection == store.selection })?.name ?? "System"
    }

    var body: some View {
        Button { choosing = true } label: {
            LabeledContent {
                Text(currentName).foregroundStyle(.secondary)
            } label: {
                Label("App Theme", systemImage: "paintpalette")
            }
            // The label and value sit at opposite ends. The blank space between them is part of the row too.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(currentName)
        .accessibilityIdentifier("suiteTheme.open")
        .sheet(isPresented: $choosing) { SuiteThemePicker(store: store) }
    }
}

private struct SuiteThemePicker: View {
    let store: SuiteThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var session = UUID()
    @State private var selection: String
    @State private var editor: EditorTarget?
    @State private var toDelete: SuiteCustomTheme?
    @State private var writeFailure = false

    init(store: SuiteThemeStore) {
        self.store = store
        _selection = State(initialValue: store.selection)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SuiteThemeSample(palette: store.palette(for: selection))
                        .listRowInsets(.init(top: 10, leading: 12, bottom: 10, trailing: 12))
                } footer: {
                    Text("Preview changes Boaz chrome, not websites, app icons, or saved Space backgrounds.")
                }
                Section("Appearance") {
                    choice("System", id: "system", note: "Keep Boaz’s default appearance", palette: nil)
                    if let catalog = store.catalog {
                        ForEach(catalog.presets) { preset in
                            choice(preset.name, id: "preset/\(preset.id)", note: preset.note, palette: preset.palette)
                        }
                    } else {
                        Text("Stock themes are unavailable. Boaz can still use System.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(store.preferences.custom) { theme in
                        HStack {
                            choice(theme.name, id: theme.selection, note: nil, palette: theme.palette)
                            Menu {
                                Button("Edit", systemImage: "pencil") { editor = .edit(theme) }
                                Button("Duplicate", systemImage: "plus.square.on.square") {
                                    editor = .new(theme.palette, source: theme.name)
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { toDelete = theme }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .accessibilityLabel("Options for \(theme.name)")
                            .accessibilityIdentifier("suiteTheme.customOptions")
                        }
                    }
                    if let seed = store.palette(for: selection) ?? store.catalog?.presets.first?.palette {
                        Button("New Custom Theme", systemImage: "plus") {
                            let preset = store.catalog?.presets.first { "preset/\($0.id)" == selection }
                            let custom = store.preferences.custom.first { $0.selection == selection }
                            editor = .new(seed, source: preset?.name ?? custom?.name ?? store.catalog?.presets.first?.name ?? "System")
                        }
                        .accessibilityIdentifier("suiteTheme.new")
                    }
                } header: {
                    Text("My Themes")
                } footer: {
                    Text("Custom themes are saved only on this device.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("App Theme")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("suiteTheme.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if store.select(selection, owner: session) { dismiss() }
                        else if store.writeFailed { writeFailure = true }
                    }
                        .disabled(selection == store.selection)
                        .accessibilityIdentifier("suiteTheme.apply")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 540, minHeight: 470, idealHeight: 630)
        #endif
        .onDisappear { store.endPreview(owner: session) }
        .sheet(item: $editor, onDismiss: restorePreview) { target in
            SuiteThemeEditor(target: target, store: store, session: session) { id in
                selection = id
            }
        }
        .alert("Delete this custom theme?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Delete", role: .destructive) {
                guard let theme = toDelete else { return }
                toDelete = nil
                if store.remove(theme.id, owner: session) {
                    if selection == theme.selection { selection = store.selection }
                    restorePreview()
                } else {
                    writeFailure = store.writeFailed
                }
            }
            Button("Cancel", role: .cancel) { toDelete = nil }
        } message: {
            Text("If the theme is active, Boaz switches back to System.")
        }
        .alert("App Theme not changed", isPresented: $writeFailure) { Button("OK", role: .cancel) {} } message: {
            Text("Boaz couldn’t save the change on this device. Your saved theme is unchanged.")
        }
    }

    private func restorePreview() {
        store.endPreview(owner: session)
        if selection != store.selection { store.preview(store.palette(for: selection), owner: session) }
    }

    private func choice(_ title: String, id: String, note: String?, palette: SuitePalette?) -> some View {
        Button {
            selection = id
            restorePreview()
        } label: {
            HStack(spacing: 12) {
                if let palette {
                    SuiteThemeSwatch(palette: palette)
                } else {
                    Image(systemName: "circle.lefthalf.filled").frame(width: 42).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if selection == id { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == id ? .isSelected : [])
        .accessibilityIdentifier("suiteTheme.choice.\(id)")
    }
}

private struct SuiteThemeSwatch: View {
    let palette: SuitePalette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            ForEach([SuiteRole.background, .main, .accent]) { role in palette.ink(role, contrast) }
        }
        .frame(width: 42, height: 20)
        .clipShape(.capsule)
        .overlay { Capsule().strokeBorder(palette.ink(.outline, contrast), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

private enum EditorTarget: Identifiable {
    case new(SuitePalette, source: String)
    case edit(SuiteCustomTheme)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let theme): theme.selection
        }
    }

    var data: (name: String, palette: SuitePalette) {
        switch self {
        case .new(let palette, let source): (String("\(source) Copy".prefix(40)), palette)
        case .edit(let theme): (theme.name, theme.palette)
        }
    }
}

private struct SuiteThemeEditor: View {
    let target: EditorTarget
    let store: SuiteThemeStore
    let session: UUID
    let saved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var name: String
    @State private var values: [String: String]
    @State private var advanced = false
    @State private var failure = false

    init(target: EditorTarget, store: SuiteThemeStore, session: UUID, saved: @escaping (String) -> Void) {
        self.target = target
        self.store = store
        self.session = session
        self.saved = saved
        let data = target.data
        _name = State(initialValue: data.name)
        _values = State(initialValue: data.palette.normal.mapValues(\.hex))
    }

    private var scheme: SuiteThemeScheme { target.data.palette.scheme }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsed: [String: SuiteRGB] { values.compactMapValues(SuiteRGB.init) }

    var body: some View {
        let issues = problems
        let palette = issues.isEmpty ? SuitePalette.custom(scheme: scheme, normal: parsed) : nil
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).accessibilityIdentifier("suiteTheme.customName")
                    if trimmed.count > 40 { Text("Use 40 characters or fewer for the name.").foregroundStyle(.secondary) }
                    LabeledContent("Base appearance", value: scheme == .dark ? "Dark" : "Light")
                    SuiteThemeSample(palette: palette ?? target.data.palette)
                }
                Section("Colors") {
                    colorField(.main)
                    colorField(.accent)
                    DisclosureGroup("Advanced Colors", isExpanded: $advanced) {
                        ForEach([SuiteRole.background, .surface, .text, .muted, .accentFill, .onAccent, .outline]) { role in
                            colorField(role)
                        }
                    }
                }
                if !issues.isEmpty {
                    Section("Check these colors") {
                        ForEach(issues, id: \.self) { Text($0) }
                    }
                    .accessibilityIdentifier("suiteTheme.colorIssues")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Custom Theme")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("suiteTheme.cancelEditor")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & Apply") { if let palette { save(palette) } }
                        .disabled(trimmed.isEmpty || trimmed.count > 40 || palette == nil)
                        .accessibilityIdentifier("suiteTheme.save")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 600)
        #endif
        .onChange(of: palette, initial: true) { _, newValue in
            if let newValue { store.preview(newValue, owner: session) }
            else { store.endPreview(owner: session) }
        }
        .alert("Theme not saved", isPresented: $failure) { Button("OK", role: .cancel) {} } message: {
            if store.writeFailed {
                Text("Boaz couldn’t save the change on this device. Your saved theme is unchanged.")
            } else {
                Text("Use a unique name for this custom theme and try again.")
            }
        }
    }

    private var problems: [String] {
        let invalid = SuiteRole.allCases.filter { parsed[$0.rawValue] == nil }
        if !invalid.isEmpty { return invalid.map { "\($0.title) needs an opaque hex color (#RRGGBB)." } }
        return SuitePalette.problems(in: parsed, scheme: scheme, high: false)
    }

    private func colorField(_ role: SuiteRole) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ColorPicker(role.title, selection: Binding(get: {
                (parsed[role.rawValue] ?? target.data.palette.color(role, increased: false))?.color ?? .clear
            }, set: { color in
                let resolved = color.resolve(in: environment)
                if let rgb = SuiteRGB(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue)) {
                    values[role.rawValue] = rgb.hex
                }
            }), supportsOpacity: false)
            TextField("\(role.title) hex", text: Binding(get: { values[role.rawValue] ?? "" },
                                                       set: { values[role.rawValue] = $0 }))
                .font(.body.monospaced())
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                .keyboardType(.asciiCapable)
                #endif
                .accessibilityIdentifier("suiteTheme.hex.\(role.rawValue)")
        }
    }

    private func save(_ palette: SuitePalette) {
        let theme: SuiteCustomTheme
        switch target {
        case .new: theme = SuiteCustomTheme(name: trimmed, palette: palette)
        case .edit(let old): theme = SuiteCustomTheme(id: old.id, name: trimmed, palette: palette)
        }
        if store.save(theme, owner: session) {
            saved(theme.selection)
            dismiss()
        } else {
            failure = true
        }
    }
}

private struct SuiteThemeSample: View {
    let palette: SuitePalette?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: "sidebar.left").foregroundStyle(palette?.ink(.accent, contrast) ?? .primary)
                Text("Boaz Preview").foregroundStyle(palette?.ink(.text, contrast) ?? .primary)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            Label("Selected tab", systemImage: "checkmark")
                .font(.callout.weight(.semibold))
                .padding(.vertical, 5).padding(.horizontal, 9)
                .foregroundStyle(palette?.ink(.onAccent, contrast) ?? .primary)
                .background(palette?.ink(.accentFill, contrast) ?? Color.primary.opacity(0.12), in: .capsule)
            Text("Site content keeps its own colors.")
                .font(.caption)
                .foregroundStyle(palette?.ink(.muted, contrast) ?? .secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette?.ink(.surface, contrast) ?? Color.clear, in: .rect(cornerRadius: 6))
        }
        .padding(12)
        .background(palette?.ink(.main, contrast) ?? Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
        .padding(4)
        .background(palette?.ink(.background, contrast) ?? Color.clear, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("suiteTheme.sample")
    }
}
