import Foundation
import GRDB

/// One remembered page (PLAN-21): a short text excerpt and its meaning vector, on this device only.
/// Never synced, and never created for a private tab or while the user has memory switched off (`PageMemoryPolicy`).
public struct PageMemory: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord, Identifiable {
    public static let databaseTableName = "pageMemory"

    /// Longest excerpt kept. Enough to find a page by meaning, small enough that the store stays small.
    public static let maxExcerptCharacters = 2_000

    public var id: String
    public var spaceID: String
    public var url: String
    public var title: String
    public var excerpt: String
    public var embedding: Data?
    public var capturedAt: Date

    public init(spaceID: String, url: URL, title: String, text: String, embedding: [Float]?, capturedAt: Date = .now) {
        let key = Self.key(for: url)
        self.id = "\(spaceID)|\(key)"
        self.spaceID = spaceID
        self.url = key
        self.title = title
        self.excerpt = Self.excerpt(of: text)
        self.embedding = embedding.map(Self.encode)
        self.capturedAt = capturedAt
    }

    /// The page's address without its fragment, so one page is one row however the reader scrolled to it.
    public static func key(for url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.fragment = nil
        return parts.string ?? url.absoluteString
    }

    /// Whitespace collapsed, cut at a word boundary.
    public static func excerpt(of text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.count > maxExcerptCharacters else { return words }
        let cut = words.prefix(maxExcerptCharacters)
        if let space = cut.lastIndex(of: " ") { return String(cut[..<space]) }
        return String(cut)
    }

    public static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public var vector: [Float]? {
        guard let embedding, !embedding.isEmpty, embedding.count % MemoryLayout<Float>.size == 0 else { return nil }
        return embedding.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// Turns text into a meaning vector. The app supplies Apple's on-device sentence embedding; tests supply a fake.
/// `nil` means "no vector for this text", and search falls back to words.
public protocol TextEmbedder: Sendable {
    func embed(_ text: String) -> [Float]?
}

/// When a page may be remembered. Memory is opt-in and off by default.
public struct PageMemoryPolicy: Sendable, Equatable {
    public var isEnabled: Bool
    public var excludedHosts: Set<String>

    public init(isEnabled: Bool = false, excludedHosts: Set<String> = []) {
        self.isEnabled = isEnabled
        self.excludedHosts = excludedHosts
    }

    public func allowsCapture(of url: URL, isPrivate: Bool) -> Bool {
        guard isEnabled, !isPrivate, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return !excludedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

public struct PageMemoryHit: Sendable, Equatable {
    public var memory: PageMemory
    public var score: Double
}
