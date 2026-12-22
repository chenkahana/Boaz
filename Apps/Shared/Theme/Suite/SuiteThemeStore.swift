import Foundation
import Observation

@MainActor @Observable
final class SuiteThemeStore {
    private static let legacyKey = "boaz.suiteAppearance.v1"
    static let shared = SuiteThemeStore(storageURL: localDocument,
                                        fallbackData: isFixture ? nil : UserDefaults.standard.data(forKey: legacyKey),
                                        catalog: {
        #if BOAZ_CHROMIUM
        let bundle = BoazRuntimeResources.bundle
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "suite-theme-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return SuiteThemeCatalog.read(data)
    }())

    // An isolated app-container file for each native synthetic run, with a stable ID across fixture relaunches.
    private static var fixtureID: UUID? {
        #if !SUITE_THEME_CORE_TESTS && (os(macOS) || (DEBUG && targetEnvironment(simulator)))
        #if os(macOS)
        let enabled = UITestMode.isActive
        #else
        let enabled = UserDefaults.standard.bool(forKey: "BoazUITest")
        #endif
        if enabled, let raw = UserDefaults.standard.string(forKey: "BoazUITestThemeRun") { return UUID(uuidString: raw) }
        #endif
        return nil
    }

    private static var isFixture: Bool { fixtureID != nil }

    private static var localDocument: URL? {
        let manager = FileManager.default
        if let fixtureID {
            return manager.temporaryDirectory.appendingPathComponent("BoazThemeUITest-\(fixtureID.uuidString).json")
        }
        return manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Boaz", isDirectory: true)
            .appendingPathComponent("SuiteAppearance", isDirectory: true)
            .appendingPathComponent("theme-v1.json")
    }

    let catalog: SuiteThemeCatalog?
    private let storageURL: URL?
    private(set) var preferences: SuiteThemePreferences
    private(set) var writeFailed = false
    private var preview: Preview?

    // A nil palette with an owner means "preview System", not "stop previewing".
    private struct Preview {
        let owner: UUID
        let palette: SuitePalette?
    }

    init(storageURL: URL?, fallbackData: Data? = nil, catalog: SuiteThemeCatalog?) {
        self.storageURL = storageURL
        self.catalog = catalog
        if let storageURL, FileManager.default.fileExists(atPath: storageURL.path) {
            preferences = .read(try? Data(contentsOf: storageURL))
        } else {
            // Preserve installs of the earlier review build without an eager write or deletion of its defaults key.
            preferences = .read(fallbackData)
        }
    }

    var selection: String { preferences.usableSelection(in: catalog) }
    var activePalette: SuitePalette? {
        if let preview { return preview.palette }
        return palette(for: selection)
    }

    func palette(for selection: String) -> SuitePalette? { preferences.resolved(selection, in: catalog) }

    func preview(_ palette: SuitePalette?, owner: UUID) {
        guard palette?.valid != false else { return }
        preview = Preview(owner: owner, palette: palette)
    }

    func endPreview(owner: UUID) {
        if preview?.owner == owner { preview = nil }
    }

    @discardableResult
    func select(_ selection: String, owner: UUID) -> Bool {
        writeFailed = false
        guard selection == "system" || palette(for: selection) != nil else { return false }
        var next = preferences
        next.selection = selection
        guard commit(next) else { return false }
        endPreview(owner: owner)
        return true
    }

    @discardableResult
    func save(_ theme: SuiteCustomTheme, owner: UUID) -> Bool {
        writeFailed = false
        guard theme.valid else { return false }
        var next = preferences
        guard !next.custom.contains(where: { $0.id != theme.id && $0.name.localizedCaseInsensitiveCompare(theme.name) == .orderedSame })
        else { return false }
        next.save(theme)
        guard commit(next) else { return false }
        endPreview(owner: owner)
        return true
    }

    @discardableResult
    func remove(_ id: UUID, owner: UUID) -> Bool {
        writeFailed = false
        var next = preferences
        next.remove(id)
        guard commit(next) else { return false }
        endPreview(owner: owner)
        return true
    }

    private func commit(_ next: SuiteThemePreferences) -> Bool {
        guard let storageURL else { writeFailed = true; return false }
        do {
            let data = try JSONEncoder().encode(next)
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Publish selection and custom profiles together, before telling a view that Save & Apply succeeded.
            try data.write(to: storageURL, options: .atomic)
            preferences = next
            return true
        } catch {
            writeFailed = true
            return false
        }
    }
}
