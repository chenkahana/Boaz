import Foundation
import GRDB

extension BoazStore {
    /// Remembers a page. The caller has already checked `PageMemoryPolicy`; a page with no readable text is skipped.
    @discardableResult
    public func rememberPage(spaceID: String, url: URL, title: String, text: String,
                             embedder: (any TextEmbedder)?, at date: Date = .now) throws -> Bool {
        let body = PageMemory.excerpt(of: text)
        guard !body.isEmpty else { return false }
        let vector = embedder?.embed(title.isEmpty ? body : title + ". " + body)
        let memory = PageMemory(spaceID: spaceID, url: url, title: title, text: body, embedding: vector, capturedAt: date)
        try writer.write { db in try memory.save(db) }
        return true
    }

    /// Best matches in one space. Meaning first (cosine of the query vector against each page); when there is no
    /// query vector or no page has one, falls back to counting the query's words in the title and excerpt.
    public func searchPageMemory(_ query: String, spaceID: String, embedder: (any TextEmbedder)?,
                                 limit: Int = 5) throws -> [PageMemoryHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let rows = try writer.read { db in
            try PageMemory.filter(Column("spaceID") == spaceID).order(Column("capturedAt").desc).limit(2_000).fetchAll(db)
        }
        var hits: [PageMemoryHit] = []
        if let q = embedder?.embed(trimmed) {
            hits = rows.compactMap { row in
                guard let v = row.vector, let score = Self.cosine(q, v) else { return nil }
                return PageMemoryHit(memory: row, score: score)
            }
        }
        if hits.isEmpty { hits = Self.keywordHits(trimmed, in: rows) }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// Forget one space's pages, or everything when `spaceID` is nil. Returns how many rows went.
    @discardableResult
    public func wipePageMemory(spaceID: String? = nil) throws -> Int {
        try writer.write { db in
            if let spaceID { return try PageMemory.filter(Column("spaceID") == spaceID).deleteAll(db) }
            return try PageMemory.deleteAll(db)
        }
    }

    /// Retention: drop pages remembered before `cutoff`.
    @discardableResult
    public func prunePageMemory(olderThan cutoff: Date) throws -> Int {
        try writer.write { db in try PageMemory.filter(Column("capturedAt") < cutoff).deleteAll(db) }
    }

    public func pageMemoryCount() throws -> Int {
        try writer.read { db in try PageMemory.fetchCount(db) }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in a.indices {
            dot += Double(a[i]) * Double(b[i]); na += Double(a[i]) * Double(a[i]); nb += Double(b[i]) * Double(b[i])
        }
        guard na > 0, nb > 0 else { return nil }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    static func keywordHits(_ query: String, in rows: [PageMemory]) -> [PageMemoryHit] {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        guard !words.isEmpty else { return [] }
        return rows.compactMap { row in
            let haystack = (row.title + " " + row.excerpt).lowercased()
            let found = words.filter { haystack.contains($0) }.count
            return found == 0 ? nil : PageMemoryHit(memory: row, score: Double(found) / Double(words.count))
        }
    }
}
