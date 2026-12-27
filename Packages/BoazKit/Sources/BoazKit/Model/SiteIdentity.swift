import Foundation

/// Which site a URL belongs to. A site is its registrable domain: `www.google.com`, `google.com` and
/// `consent.google.com` are one site, while `google.co.uk` and `example.co.uk` are two.
///
/// The iPhone app uses it to tell a site's own navigation from a jump to another site. A tapped link that
/// stays on the page's site belongs to the page, so it loads in Boaz instead of being handed to the site's
/// app (#353).
public enum SiteIdentity {
    /// Second-level labels that belong to a country's public suffix (`co.uk`, `co.il`, `com.au`), so a site
    /// keeps the label in front of them.
    private static let twoLabelSuffixes: Set<String> = [
        "ac", "co", "com", "edu", "go", "gob", "gov", "ltd", "mil", "ne", "net", "nic", "or", "org", "plc", "sch",
    ]

    /// The host of a URL, lowercased and without a trailing dot. Nil when the URL has no host.
    public static func host(of url: URL?) -> String? {
        guard var value = url?.host()?.lowercased() else { return nil }
        while value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty ? nil : value
    }

    /// The site a URL belongs to: its registrable domain, or its host when that is all there is (an IP
    /// address, `localhost`).
    public static func site(of url: URL?) -> String? {
        guard let host = host(of: url) else { return nil }
        let labels = host.split(separator: ".")
        guard labels.count > 2, !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return host }
        if labels[labels.count - 1].count == 2, twoLabelSuffixes.contains(String(labels[labels.count - 2])) {
            return labels.suffix(3).joined(separator: ".")
        }
        return labels.suffix(2).joined(separator: ".")
    }

    /// Whether two URLs are on the same site. A missing side is never the same site, so a caller with no page
    /// yet keeps the decision it made before it had one.
    public static func isSameSite(_ one: URL?, _ other: URL?) -> Bool {
        guard let a = site(of: one), let b = site(of: other) else { return false }
        return a == b
    }
}
