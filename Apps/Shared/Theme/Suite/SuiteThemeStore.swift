import Foundation
import Observation

@MainActor @Observable
final class SuiteThemeStore {
    static let key = "boaz.suiteAppearance.v1"
    static let shared = SuiteThemeStore(defaults: localDefaults, catalog: {
        #if BOAZ_CHROMIUM
        let bundle = BoazRuntimeResources.bundle
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "suite-theme-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return SuiteThemeCatalog.read(data)
    }())

    // An isolated UserDefaults domain for native synthetic runs, never for a normal or distribution launch.
    private static var localDefaults: UserDefaults {
        let standard = UserDefaults.standard
        #if !SUITE_THEME_CORE_TESTS && (os(macOS) || (DEBUG && targetEnvironment(simulator)))
        #if os(macOS)
        let fixtureMode = UITestMode.isActive
        #else
        let fixtureMode = standard.bool(forKey: "BoazUITest")
        #endif
        if fixtureMode, let raw = standard.string(forKey: "BoazUITestThemeRun"), let run = UUID(uuidString: raw),
           let fixture = UserDefaults(suiteName: "com.chenkahana.boaz.theme-fixture.\(run.uuidString)") { return fixture }
        #endif
        return standard
    }

    let catalog: SuiteThemeCatalog?
    private let defaults: UserDefaults
    private(set) var preferences: SuiteThemePreferences
    private var preview: Preview?

    // A nil palette with an owner means "preview System", not "stop previewing".
    private struct Preview {
        let owner: UUID
        let palette: SuitePalette?
    }

    init(defaults: UserDefaults = .standard, catalog: SuiteThemeCatalog?) {
        self.defaults = defaults
        self.catalog = catalog
        preferences = .read(defaults.data(forKey: Self.key))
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
        guard selection == "system" || palette(for: selection) != nil else { return false }
        var next = preferences
        next.selection = selection
        guard commit(next) else { return false }
        endPreview(owner: owner)
        return true
    }

    @discardableResult
    func save(_ theme: SuiteCustomTheme, owner: UUID) -> Bool {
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
        var next = preferences
        next.remove(id)
        guard commit(next) else { return false }
        endPreview(owner: owner)
        return true
    }

    private func commit(_ next: SuiteThemePreferences) -> Bool {
        guard let data = try? JSONEncoder().encode(next) else { return false }
        defaults.set(data, forKey: Self.key)
        preferences = next
        return true
    }
}
