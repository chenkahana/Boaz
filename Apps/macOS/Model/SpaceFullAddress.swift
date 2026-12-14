import BoazKit
import Foundation

/// Customize Space's "Show the full address": a regular expression per space, matched against the whole address of
/// the page in front (host, path and query). A page that matches shows its full address above it; others keep the
/// sidebar's host-only address. Only the pattern is saved, on this Mac, never the addresses it matched.
enum SpaceFullAddress {
    static let key = "spaceFullAddressPatterns"
    @MainActor private static var compiled: [String: NSRegularExpression] = [:]
    @MainActor private static var answers: [String: Bool] = [:]

    /// Whether `url` matches `pattern`, anywhere in its address. An empty or invalid pattern matches nothing, and so
    /// does a match that runs past 20 ms (a pattern that backtracks without end never stalls the window); answers
    /// are kept, so a page pays for its address once.
    @MainActor static func matches(_ pattern: String?, _ url: URL) -> Bool {
        guard let pattern, !pattern.isEmpty else { return false }
        let address = url.absoluteString
        let key = pattern + "\n" + address
        if let known = answers[key] { return known }
        let regex: NSRegularExpression
        if let hit = compiled[pattern] {
            regex = hit
        } else {
            guard let made = try? NSRegularExpression(pattern: pattern) else { return false }
            compiled[pattern] = made
            regex = made
        }
        let deadline = Date.now.addingTimeInterval(0.02)
        var found = false
        regex.enumerateMatches(in: address, options: .reportProgress, range: NSRange(address.startIndex..., in: address)) {
            match, _, stop in
            if match != nil { found = true }
            if match != nil || Date.now > deadline { stop.pointee = true }
        }
        if answers.count > 500 { answers.removeAll() }
        answers[key] = found
        return found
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
