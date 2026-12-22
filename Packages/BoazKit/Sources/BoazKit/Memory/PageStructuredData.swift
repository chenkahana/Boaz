import Foundation

/// Facts a page states only in its JSON-LD, which its readable text leaves out: a recipe's total time is often drawn
/// outside the article, so Ask answered from the one step ("simmer for 30 minutes") it could read.
public enum PageStructuredData {
    static let lead = "Recipe: "
    private static let recipeTypes: Set = ["Recipe", "http://schema.org/Recipe", "https://schema.org/Recipe"]

    /// "Recipe: Red Lentil Soup. Prep time: 10 minutes. Cook time: 40 minutes. Total time: 50 minutes.", from a page's
    /// JSON-LD blocks. Nil without a recipe that says its times, or with several: which one is meant isn't known.
    public static func recipeLine(jsonLD blocks: [String]) -> String? {
        let lines = Set(blocks.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }.flatMap(recipeLines))
        return lines.count == 1 ? lines.first : nil
    }

    /// `text` under its recipe line, when it has one.
    public static func text(_ text: String, jsonLD blocks: [String]) -> String {
        recipeLine(jsonLD: blocks).map { "\($0)\n\(text)" } ?? text
    }

    private static func recipeLines(in json: Any) -> [String] {
        if let list = json as? [Any] { return list.flatMap(recipeLines) }
        guard let node = json as? [String: Any] else { return [] }
        let types = node["@type"] as? [String] ?? [node["@type"] as? String].compactMap { $0 }
        guard !recipeTypes.isDisjoint(with: types) else { return node.values.flatMap(recipeLines) }
        let times = [("Prep time", "prepTime"), ("Cook time", "cookTime"), ("Total time", "totalTime")]
            .compactMap { label, key in (node[key] as? String).flatMap(duration).map { "\(label): \($0)." } }
        guard !times.isEmpty else { return [] }
        let name = (node["name"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return [([lead + name.clipped(to: 80) + "."] + times).joined(separator: " ")]
    }

    /// "PT1H15M" → "1 hour 15 minutes", "PT90M" → "1 hour 30 minutes". Nil for no time, or anything else.
    static func duration(_ iso: String) -> String? {
        guard let match = iso.uppercased().wholeMatch(of: #/P(?:(\d{1,3})D)?(?:T(?:(\d{1,4})H)?(?:(\d{1,5})M)?(?:[\d.]+S)?)?/#)
        else { return nil }
        func number(_ text: Substring?) -> Int { text.flatMap { Int($0) } ?? 0 }
        let minutes = (number(match.output.1) * 24 + number(match.output.2)) * 60 + number(match.output.3)
        guard minutes > 0 else { return nil }
        return [(minutes / 60, "hour"), (minutes % 60, "minute")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " ")
    }
}

extension String {
    /// At most `limit` characters, "…" included, cut between words: a listing cut mid-word ("a starter and le…") comes
    /// back mid-word in the model's answer. A text with no space near the cut (Chinese, an address) is cut where it is.
    public func clipped(to limit: Int) -> String {
        guard count > limit else { return self }
        let window = prefix(limit - 1)
        if self[window.endIndex].isWhitespace { return window + "…" }
        return window[..<(window.suffix(30).lastIndex(where: \.isWhitespace) ?? window.endIndex)] + "…"
    }
}
