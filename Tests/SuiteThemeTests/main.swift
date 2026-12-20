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

// The harness calls two independent processes on the same fixture file; a reused app observation cache cannot pass.
if CommandLine.arguments.count == 4 {
    let storage = URL(fileURLWithPath: CommandLine.arguments[3])
    let store = SuiteThemeStore(storageURL: storage, catalog: catalog)
    if CommandLine.arguments[2] == "write" {
        let preset = catalog.presets.first { $0.id == "bright" }!.palette
        require(store.select("preset/bright", owner: UUID()), "Could not commit initial stock theme")
        var values = preset.normal
        values["main"] = SuiteRGB("#EFF2FB")
        let palette = SuitePalette.custom(scheme: .light, normal: values)!
        require(store.save(SuiteCustomTheme(name: "Across processes", palette: palette), owner: UUID()), "Could not commit custom theme")
    } else {
        require(CommandLine.arguments[2] == "read", "Unknown process mode")
        require(store.preferences.custom.count == 1 && store.preferences.custom.first?.name == "Across processes",
                "Custom theme did not persist across processes")
        require(store.selection == store.preferences.custom.first?.selection && store.activePalette?.normal["main"]?.hex == "#EFF2FB",
                "The custom choice or exact color did not survive process restart")
        print("Separate process restored the newly saved custom name, selection, and exact color")
    }
    exit(0)
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BoazSuiteThemeTests.\(UUID().uuidString)")
let file = folder.appendingPathComponent("theme-v1.json")
defer { try? FileManager.default.removeItem(at: folder) }
let first = SuiteThemeStore(storageURL: file, catalog: catalog)
let a = UUID(), b = UUID()
require(first.selection == "system" && first.activePalette == nil, "Fresh install does not preserve System")
require(!FileManager.default.fileExists(atPath: file.path), "Initialization wrote new defaults")
for preset in catalog.presets {
    let id = "preset/\(preset.id)"
    require(first.select(id, owner: a), "Could not pick \(id)")
    let restarted = SuiteThemeStore(storageURL: file, catalog: catalog)
    require(restarted.activePalette == preset.palette && restarted.selection == id, "Selection drifted after reopen")
}
let bright = catalog.presets.first { $0.id == "bright" }!.palette
let noir = catalog.presets.first { $0.id == "noir" }!.palette
require(first.select("preset/bright", owner: a), "Bright selection failed")
let original = try Data(contentsOf: file)
first.preview(noir, owner: a)
require(first.activePalette == noir && first.selection == "preset/bright", "Preview committed or did not display")
first.preview(nil, owner: b)
first.endPreview(owner: a)
require(first.activePalette == nil, "An older window cancelled the current window's System preview")
first.endPreview(owner: b)
require(first.activePalette == bright && (try? Data(contentsOf: file)) == original, "Cancel wrote defaults or did not restore")
require(!first.select("preset/unknown", owner: a), "A missing stock theme committed")

var values = bright.normal
values["main"] = SuiteRGB("#EFF2FB")
let palette = SuitePalette.custom(scheme: .light, normal: values)!
require(palette.normal == values && palette.valid, "Custom normal colors drifted or high contrast was not readable")
var custom = SuiteCustomTheme(name: "My Boaz", palette: palette)
require(first.save(custom, owner: a) && first.selection == custom.selection, "Create and apply failed")
let second = SuiteThemeStore(storageURL: file, catalog: catalog)
require(second.preferences.custom == [custom] && second.activePalette == palette, "Custom palette did not survive reopen")
require(!second.save(SuiteCustomTheme(name: "my boaz", palette: palette), owner: b), "Duplicate name should not save")
custom.name = "Revised Boaz"
require(second.save(custom, owner: b) && second.preferences.custom == [custom], "Edit forked the original ID")
require(second.remove(custom.id, owner: b) && second.selection == "system", "Removing the active custom did not restore System")
let third = SuiteThemeStore(storageURL: file, catalog: catalog)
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
    try bytes.write(to: file, options: .atomic)
    let recovered = SuiteThemeStore(storageURL: file, catalog: catalog)
    require(recovered.activePalette == nil && recovered.selection == "system", "Unknown or corrupt preferences did not fall back")
    require((try? Data(contentsOf: file)) == bytes, "Fallback deleted raw preference data")
}
let unavailable = SuiteThemeStore(storageURL: file.appendingPathComponent("illegal-child.json"), catalog: catalog)
require(!unavailable.select("preset/bright", owner: b) && unavailable.writeFailed && unavailable.activePalette == nil,
        "Failed writes must not change the effective committed theme or signal success")
let prior = try JSONEncoder().encode(SuiteThemePreferences(selection: "preset/neon"))
let legacyFile = folder.appendingPathComponent("legacy.json")
let legacy = SuiteThemeStore(storageURL: legacyFile, fallbackData: prior, catalog: catalog)
require(legacy.selection == "preset/neon" && !FileManager.default.fileExists(atPath: legacyFile.path),
        "Legacy candidate preferences were changed eagerly")
require(legacy.select("preset/bright", owner: b), "Could not commit an explicit change from a legacy preference")
require(SuiteThemeStore(storageURL: legacyFile, fallbackData: prior, catalog: catalog).selection == "preset/bright",
        "Old defaults replaced a newer file")
print("Suite theme core passed: \(catalog.catalogVersion), \(catalog.sourceSHA256), six presets in both contrast levels, switching, preview ownership/cancel, custom lifecycle, invalid inputs and preserved fallback data")
