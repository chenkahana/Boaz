import Foundation

func require(_ condition: @autoclosure () -> Bool, _ description: String) {
    if !condition() { fatalError(description) }
}

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let catalog = SuiteThemeCatalog.read(data)!
let ids = Set(catalog.presets.map(\.id))
require(ids == ["noir", "bright", "nightshade", "neon", "linen", "tide"], "Stock preset IDs drifted")
for preset in catalog.presets {
    require(preset.palette.valid, "Normal or Increase Contrast failed for \(preset.id)")
    require(preset.palette.color(.background, increased: false) == preset.palette.color(.background, increased: true),
            "Increase Contrast may not change the base colors")
}
require(SuiteThemeCatalog.read(Data("{}".utf8)) == nil, "Invalid catalog must not load")
for invalid in ["#11223344", "112233", "#AA+0FF", "#FFZZFF", " #FFFFFF", "#１２３４５６"] {
    require(SuiteRGB(invalid) == nil, "Non-opaque or malformed color accepted")
}
require(SuiteRGB("#a1b2c3")?.hex == "#A1B2C3", "Hex normalization changed the actual color")

let domain = "BoazSuiteThemeTests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: domain)!
defer { defaults.removePersistentDomain(forName: domain) }
let first = SuiteThemeStore(defaults: defaults, catalog: catalog)
let a = UUID(), b = UUID()
require(first.selection == "system" && first.activePalette == nil, "Fresh install does not preserve System")
require(defaults.data(forKey: SuiteThemeStore.key) == nil, "Initialization wrote new defaults")
for preset in catalog.presets {
    let id = "preset/\(preset.id)"
    require(first.select(id, owner: a), "Could not pick \(id)")
    let restarted = SuiteThemeStore(defaults: defaults, catalog: catalog)
    require(restarted.activePalette == preset.palette && restarted.selection == id, "Selection drifted after reopen")
}
let bright = catalog.presets.first { $0.id == "bright" }!.palette
let noir = catalog.presets.first { $0.id == "noir" }!.palette
require(first.select("preset/bright", owner: a), "Bright selection failed")
let original = defaults.data(forKey: SuiteThemeStore.key)
first.preview(noir, owner: a)
require(first.activePalette == noir && first.selection == "preset/bright", "Preview committed or did not display")
first.preview(nil, owner: b)
first.endPreview(owner: a)
require(first.activePalette == nil, "An older window cancelled the current window's System preview")
first.endPreview(owner: b)
require(first.activePalette == bright && defaults.data(forKey: SuiteThemeStore.key) == original, "Cancel wrote defaults or did not restore")
require(!first.select("preset/unknown", owner: a), "A missing stock theme committed")

var values = bright.normal
values["main"] = SuiteRGB("#EFF2FB")
let palette = SuitePalette.custom(scheme: .light, normal: values)!
require(palette.normal == values && palette.valid, "Custom normal colors drifted or high contrast was not readable")
var custom = SuiteCustomTheme(name: "My Boaz", palette: palette)
require(first.save(custom, owner: a) && first.selection == custom.selection, "Create and apply failed")
let second = SuiteThemeStore(defaults: defaults, catalog: catalog)
require(second.preferences.custom == [custom] && second.activePalette == palette, "Custom palette did not survive reopen")
require(!second.save(SuiteCustomTheme(name: "my boaz", palette: palette), owner: b), "Duplicate name should not save")
custom.name = "Revised Boaz"
require(second.save(custom, owner: b) && second.preferences.custom == [custom], "Edit forked the original ID")
require(second.remove(custom.id, owner: b) && second.selection == "system", "Removing the active custom did not restore System")
let third = SuiteThemeStore(defaults: defaults, catalog: catalog)
require(third.preferences.custom.isEmpty && third.activePalette == nil, "Deletion did not survive reopen")
values["main"] = .black
require(SuitePalette.custom(scheme: .light, normal: values) == nil, "Wrong-scheme custom draft passed")
values = bright.normal
values["accent"] = values["main"]
require(SuitePalette.custom(scheme: .light, normal: values) == nil, "Unreadable accent passed contrast checking")

let fixtures = [Data("{\"schemaVersion\":1,\"selection\":\"preset/unknown\",\"custom\":[]}".utf8),
                Data("{\"schemaVersion\":1,\"selection\":\"custom/\(UUID())\",\"custom\":[]}".utf8),
                Data("{\"schemaVersion\":99,\"selection\":\"preset/bright\",\"custom\":[]}".utf8), Data([0x42, 0xA0])]
for bytes in fixtures {
    defaults.set(bytes, forKey: SuiteThemeStore.key)
    let recovered = SuiteThemeStore(defaults: defaults, catalog: catalog)
    require(recovered.activePalette == nil && recovered.selection == "system", "Unknown or corrupt preferences did not fall back")
    require(defaults.data(forKey: SuiteThemeStore.key) == bytes, "Fallback deleted raw preference data")
}
print("Suite theme core passed: \(catalog.catalogVersion), \(catalog.sourceSHA256), six presets in both contrast levels, switching, preview ownership/cancel, custom lifecycle, invalid inputs and preserved fallback data")
