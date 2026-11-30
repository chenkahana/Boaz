import Accelerate
import Foundation
import NaturalLanguage

/// A sentence embedder for page memory. `nil` when the text's language has no sentence embedding (e.g. Hebrew today).
public protocol SentenceEmbedder: Sendable {
    func embed(_ text: String) -> (language: String, vector: [Float])?
}

/// `NLLanguageRecognizer` + `NLEmbedding.sentenceEmbedding(for:)`.
public struct NLSentenceEmbedder: SentenceEmbedder {
    public init() {}

    public func embed(_ text: String) -> (language: String, vector: [Float])? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage,
              let embedding = NLEmbedding.sentenceEmbedding(for: language),
              let vector = embedding.vector(for: text) else { return nil }
        return (language: language.rawValue, vector: vector.map(Float.init))
    }
}

public struct PageMemoryHit: Sendable, Hashable {
    public let page: PageMemory   // vector stripped
    public let score: Double
    public let snippet: String    // ~240 chars around the first term hit, else the lead
}

/// All page-memory writes go through here, so the in-memory vector cache stays right.
public actor PageMemoryRetrieval {
    private let store: BoazStore
    private let embedder: any SentenceEmbedder
    /// Per (profileID, language), invalidated by `remember`, `forget*` and `purge`.
    private var vectorCache: [String: [(id: String, vector: [Float])]] = [:]

    public init(store: BoazStore, embedder: any SentenceEmbedder = NLSentenceEmbedder()) {
        self.store = store
        self.embedder = embedder
    }

    /// Hash → skip re-embedding if the text is unchanged; embed title + lead(1_000) otherwise.
    public func remember(profileID: String, spaceID: String?, url: URL, title: String, host: String,
                         text: String, at date: Date = .now) async throws {
        let excerpt = String(text.prefix(PageMemoryPolicy.maxExcerpt))
        let hash = PageMemory.contentHash(excerpt)
        let normalizedURL = BoazStore.normalizedPageURL(url)
        let existing = try await store.pageMemoryRow(profileID: profileID, url: normalizedURL)
        if let existing, existing.contentHash == hash {
            try await store.touchPageMemory(profileID: profileID, url: normalizedURL, at: date)
            return
        }
        let embedInput = title + "\n" + String(excerpt.prefix(1_000))
        let embedded = embedder.embed(embedInput)
        let page = PageMemory(
            id: existing?.id ?? UUID().uuidString, profileID: profileID, spaceID: spaceID, url: normalizedURL,
            host: host, title: title, text: excerpt, contentHash: hash, language: embedded?.language,
            vector: embedded.map { Self.encode($0.vector) }, capturedAt: existing?.capturedAt ?? date,
            lastVisitedAt: date)
        try await store.rememberPage(page)
        if let language = embedded?.language { invalidate(profileID: profileID, language: language) }
        if let oldLanguage = existing?.language, oldLanguage != embedded?.language {
            invalidate(profileID: profileID, language: oldLanguage)
        }
    }

    public func search(_ query: String, profileID: String, preferSpaceID: String?,
                       limit: Int = 5, now: Date = .now) async throws -> [PageMemoryHit] {
        let terms = Self.terms(from: query)
        guard !terms.isEmpty else { return [] }

        var byID: [String: PageMemory] = [:]
        for page in try await store.pageMemoryCandidates(profileID: profileID, terms: terms, limit: 200) {
            byID[page.id] = page
        }

        let queryEmbedding = embedder.embed(query)
        var cosineByID: [String: Double] = [:]
        if let queryEmbedding {
            let candidateVectors = try await vectors(profileID: profileID, language: queryEmbedding.language)
            let topCosine = candidateVectors
                .map { (id: $0.id, cos: Self.cosineSimilarity($0.vector, queryEmbedding.vector)) }
                .sorted { $0.cos > $1.cos }
                .prefix(50)
            for (id, cos) in topCosine {
                cosineByID[id] = Double(max(0, min(1, cos)))
                if byID[id] == nil, let page = try await store.pageMemory(ids: [id]).first {
                    byID[id] = page
                }
            }
        }

        let hasEmbedding = queryEmbedding != nil
        let hits: [PageMemoryHit] = byID.values.compactMap { page in
            let kw = Self.keywordScore(page: page, terms: terms)
            let cos = cosineByID[page.id] ?? 0
            let ageDays = max(0, now.timeIntervalSince(page.lastVisitedAt)) / 86_400
            let recency = 0.10 * exp(-ageDays / 30)
            let spaceBoost = (preferSpaceID != nil && page.spaceID == preferSpaceID) ? 0.05 : 0.0
            let score = hasEmbedding ? (0.55 * cos + 0.45 * kw + recency + spaceBoost) : (kw + recency + spaceBoost)
            guard score >= 0.15 else { return nil }
            return PageMemoryHit(page: Self.stripVector(page), score: score, snippet: Self.snippet(for: page, terms: terms))
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    public func forget(spaceID: String) async throws {
        try await store.forgetPageMemory(spaceID: spaceID)
        vectorCache.removeAll()
    }

    public func forgetAll() async throws {
        try await store.forgetAllPageMemory()
        vectorCache.removeAll()
    }

    public func purge(retentionDays: Int, now: Date = .now) async throws {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        _ = try await store.purgePageMemory(before: cutoff)
        vectorCache.removeAll()
    }

    // MARK: Vector cache

    private func vectors(profileID: String, language: String) async throws -> [(id: String, vector: [Float])] {
        let key = "\(profileID)|\(language)"
        if let cached = vectorCache[key] { return cached }
        let decoded = try await store.pageMemoryVectors(profileID: profileID, language: language)
            .map { (id: $0.id, vector: Self.decode($0.vector)) }
        vectorCache[key] = decoded
        return decoded
    }

    private func invalidate(profileID: String, language: String) {
        vectorCache.removeValue(forKey: "\(profileID)|\(language)")
    }

    // MARK: Vector encoding

    static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func decode(_ data: Data) -> [Float] {
        data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, normA: Float = 0, normB: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        vDSP_dotpr(a, 1, a, 1, &normA, vDSP_Length(a.count))
        vDSP_dotpr(b, 1, b, 1, &normB, vDSP_Length(b.count))
        guard normA > 0, normB > 0 else { return 0 }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }

    // MARK: Terms and scoring (fixed and documented, so the tests can pin it)

    private static let stopwords: Set<String> = [
        "the", "a", "an", "that", "i", "used", "to", "for", "of", "tab", "page", "is", "was",
        "my", "me", "on", "in", "and", "with", "did", "do", "it", "this",
    ]

    static func terms(from query: String) -> [String] {
        query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopwords.contains($0) }
    }

    /// Title hit 3, url/host hit 2, text hit 1. Divided by 3 × termCount, so it lands in [0, 1].
    static func keywordScore(page: PageMemory, terms: [String]) -> Double {
        guard !terms.isEmpty else { return 0 }
        var hits = 0.0
        for term in terms {
            if page.title.localizedCaseInsensitiveContains(term) { hits += 3 }
            if page.url.absoluteString.localizedCaseInsensitiveContains(term)
                || page.host.localizedCaseInsensitiveContains(term) { hits += 2 }
            if page.text.localizedCaseInsensitiveContains(term) { hits += 1 }
        }
        return min(1, hits / (3 * Double(terms.count)))
    }

    static func snippet(for page: PageMemory, terms: [String]) -> String {
        let text = page.text
        for term in terms {
            guard let range = text.range(of: term, options: .caseInsensitive) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -120, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
            return String(text[start..<end])
        }
        return String(text.prefix(240))
    }

    static func stripVector(_ page: PageMemory) -> PageMemory {
        var page = page
        page.vector = nil
        return page
    }
}
