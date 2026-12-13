import BoazKit
import Foundation

/// Customize Space's "Show the full address": a regular expression per space, matched against the whole address of
/// the page in front (host, path and query). A page that matches shows its full address above it; others keep the
/// sidebar's host-only address. Only the pattern is saved, on this Mac, never the addresses it matched.
enum SpaceFullAddress {
    static let key = "spaceFullAddressPatterns"
    @MainActor private static var compiled: [String: NSRegularExpression] = [:]

    /// Whether `url` matches `pattern`, anywhere in its address. An empty or invalid pattern matches nothing.
    @MainActor static func matches(_ pattern: String?, _ url: URL) -> Bool {
        guard let pattern, !pattern.isEmpty else { return false }
        let regex: NSRegularExpression
        if let hit = compiled[pattern] {
            regex = hit
        } else {
            guard let made = try? NSRegularExpression(pattern: pattern) else { return false }
            compiled[pattern] = made
            regex = made
        }
        let address = url.absoluteString
        return regex.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) != nil
    }
}

extension MacModel {
    func fullAddressPattern(in space: Space) -> String? { fullAddressPatterns[space.id] }

    /// Customize Space's Save; an empty pattern turns the full address off for the space.
    func saveFullAddressPattern(_ pattern: String, in space: Space) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fullAddressPatterns[space.id] != (trimmed.isEmpty ? nil : trimmed) else { return }
        fullAddressPatterns[space.id] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(fullAddressPatterns, forKey: SpaceFullAddress.key)
    }
}
