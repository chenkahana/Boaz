import Foundation

enum SuiteThemeScheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case light, dark
    var id: Self { self }
}

enum SuiteRole: String, CaseIterable, Identifiable, Sendable {
    case main, accent, background, surface, text, muted, accentFill, onAccent, outline
    var id: Self { self }

    static let bases: [Self] = [.background, .surface, .main]
    static let inks: [Self] = [.text, .muted, .accent, .accentFill, .onAccent, .outline]

    var title: String {
        switch self {
        case .main: "Main"
        case .accent: "Accent"
        case .background: "Background"
        case .surface: "Surface"
        case .text: "Text"
        case .muted: "Secondary text"
        case .accentFill: "Filled control"
        case .onAccent: "Filled control text"
        case .outline: "Outline"
        }
    }
}

/// Strict, opaque sRGB. Color picker inputs convert to this representation once before validation.
struct SuiteRGB: Codable, Equatable, Sendable {
    let hex: String
    let bytes: [Int]

    init?(_ raw: String) {
        let scalars = Array(raw.utf8)
        guard scalars.count == 7, scalars[0] == 35,
              scalars.dropFirst().allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let value = Int(raw.dropFirst(), radix: 16) else { return nil }
        self.init([(value >> 16) & 255, (value >> 8) & 255, value & 255])
    }

    private init(_ bytes: [Int]) {
        self.bytes = bytes
        hex = String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    init?(red: Double, green: Double, blue: Double) {
        guard [red, green, blue].allSatisfy(\.isFinite) else { return nil }
        self.init([red, green, blue].map { Int((min(1, max(0, $0)) * 255).rounded(.toNearestOrEven)) })
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let rgb = Self(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected opaque sRGB #RRGGBB")
        }
        self = rgb
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    static let white = Self([255, 255, 255])
    static let black = Self([0, 0, 0])

    private var luminance: Double {
        let channels = bytes.map { byte -> Double in
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
    }

    func ratio(on base: Self) -> Double {
        let a = luminance, b = base.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// For high contrast only. Never mutates a color the user typed in the normal palette.
    func nearestReadable(on bases: [Self], minimum: Double) -> Self? {
        if bases.allSatisfy({ ratio(on: $0) >= minimum }) { return self }
        for step in 1...255 {
            for target in [Self.black, .white] {
                let candidate = Self(zip(bytes, target.bytes).map { a, b in
                    Int((Double(a) + Double(step) * Double(b - a) / 255).rounded(.toNearestOrEven))
                })
                if bases.allSatisfy({ candidate.ratio(on: $0) >= minimum }) { return candidate }
            }
        }
        return nil
    }
}

struct SuitePalette: Codable, Equatable, Sendable {
    let scheme: SuiteThemeScheme
    let normal: [String: SuiteRGB]
    let increased: [String: SuiteRGB]

    func color(_ role: SuiteRole, increased high: Bool) -> SuiteRGB? {
        (high ? increased[role.rawValue] : nil) ?? normal[role.rawValue]
    }

    var valid: Bool {
        Set(normal.keys) == Set(SuiteRole.allCases.map(\.rawValue)) &&
        Set(increased.keys) == Set(SuiteRole.inks.map(\.rawValue)) &&
        Self.problems(in: normal, scheme: scheme, high: false).isEmpty &&
        Self.problems(in: normal.merging(increased) { _, ink in ink }, scheme: scheme, high: true).isEmpty
    }

    static func problems(in values: [String: SuiteRGB], scheme: SuiteThemeScheme, high: Bool) -> [String] {
        var issues: [String] = []
        func check(_ ink: SuiteRGB?, on background: SuiteRGB?, minimum: Double, name: String) {
            guard let ink, let background, ink.ratio(on: background) >= minimum else {
                issues.append("\(name) needs \(minimum.formatted()):1 contrast.")
                return
            }
        }
        let label: SuiteRGB = scheme == .dark ? .white : .black
        for base in SuiteRole.bases {
            let background = values[base.rawValue]
            check(label, on: background, minimum: 7, name: "\(base.title) in \(scheme.rawValue) appearance")
            for (role, floor): (SuiteRole, Double) in [(.text, 7), (.muted, high ? 7 : 4.5),
                                                      (.accent, high ? 7 : 4.5), (.outline, high ? 4.5 : 3), (.accentFill, 3)] {
                check(values[role.rawValue], on: background, minimum: floor, name: "\(role.title) on \(base.title)")
            }
        }
        check(values["onAccent"], on: values["accentFill"], minimum: high ? 7 : 4.5,
              name: "Filled control text on its fill")
        return issues
    }

    /// Build accessibility ink variants only after normal colors pass. All stored role values are explicit.
    static func custom(scheme: SuiteThemeScheme, normal: [String: SuiteRGB]) -> Self? {
        guard Set(normal.keys) == Set(SuiteRole.allCases.map(\.rawValue)),
              problems(in: normal, scheme: scheme, high: false).isEmpty else { return nil }
        let bases = SuiteRole.bases.compactMap { normal[$0.rawValue] }
        var high: [String: SuiteRGB] = [:]
        for role in SuiteRole.inks where role != .onAccent {
            high[role.rawValue] = normal[role.rawValue]?.nearestReadable(on: bases, minimum: role == .outline ? 4.5 : 7)
        }
        if let fill = high[SuiteRole.accentFill.rawValue] {
            high[SuiteRole.onAccent.rawValue] = normal[SuiteRole.onAccent.rawValue]?.nearestReadable(on: [fill], minimum: 7)
        }
        let palette = Self(scheme: scheme, normal: normal, increased: high)
        return palette.valid ? palette : nil
    }
}

struct SuiteThemeCatalog: Decodable, Sendable {
    struct Preset: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let note: String
        let palette: SuitePalette

        init(from decoder: any Decoder) throws {
            let metadata = try decoder.container(keyedBy: Keys.self)
            id = try metadata.decode(String.self, forKey: .id)
            name = try metadata.decode(String.self, forKey: .name)
            note = try metadata.decode(String.self, forKey: .note)
            palette = try SuitePalette(from: decoder)
        }

        private enum Keys: String, CodingKey { case id, name, note }
    }

    let schemaVersion: Int
    let catalogVersion: String
    let colorSpace: String
    let sourceSHA256: String
    let presets: [Preset]

    static func read(_ data: Data) -> Self? {
        guard let catalog = try? JSONDecoder().decode(Self.self, from: data),
              catalog.schemaVersion == 1, catalog.colorSpace == "sRGB", catalog.presets.count >= 6,
              Set(catalog.presets.map(\.id)).count == catalog.presets.count,
              catalog.presets.allSatisfy({ !$0.name.isEmpty && $0.id != "system" &&
                  $0.id.range(of: "^[a-z][a-z0-9-]+$", options: .regularExpression) != nil && $0.palette.valid })
        else { return nil }
        return catalog
    }
}

struct SuiteCustomTheme: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var palette: SuitePalette

    var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 40 && palette.valid }
    var selection: String { "custom/\(id.uuidString)" }
}

/// One local document so a custom palette never becomes the selected theme before it is saved.
struct SuiteThemePreferences: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var selection = "system"
    var custom: [SuiteCustomTheme] = []

    static func read(_ data: Data?) -> Self {
        guard let data, let decoded = try? JSONDecoder().decode(Self.self, from: data), decoded.schemaVersion == 1,
              Set(decoded.custom.map(\.id)).count == decoded.custom.count, decoded.custom.allSatisfy(\.valid) else { return Self() }
        return decoded
    }

    func resolved(_ selection: String, in catalog: SuiteThemeCatalog?) -> SuitePalette? {
        if selection.hasPrefix("preset/") {
            return catalog?.presets.first { "preset/\($0.id)" == selection }?.palette
        }
        return custom.first { $0.selection == selection }?.palette
    }

    func usableSelection(in catalog: SuiteThemeCatalog?) -> String {
        resolved(selection, in: catalog) == nil ? "system" : selection
    }

    mutating func save(_ theme: SuiteCustomTheme) {
        if let index = custom.firstIndex(where: { $0.id == theme.id }) { custom[index] = theme } else { custom.append(theme) }
        selection = theme.selection
    }

    mutating func remove(_ id: UUID) {
        guard let removed = custom.first(where: { $0.id == id }) else { return }
        custom.removeAll { $0.id == id }
        if selection == removed.selection { selection = "system" }
    }
}
