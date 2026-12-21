import Foundation
import GRDB

/// Passage and query often require different model prompt prefixes. Both return vectors in the same space.
public enum PageMemorySemanticInput: Sendable {
    case passage
    case query
}

/// Does not send text anywhere. `version` identifies weights, tokenization and pooling together; changing any
/// of them requires a new version even if the dimensions stay the same.
public protocol PageMemorySemanticEmbedding: Sendable {
    var version: String { get }
    var dimensions: Int { get }
    func embed(_ text: String, as input: PageMemorySemanticInput) throws -> [Float]?
    /// Maps raw model similarity to retrieval confidence in [0, 1]. Zero rejects unrelated candidates;
    /// model-specific score distributions must be calibrated on a held-out page-memory corpus.
    func confidence(forCosine cosine: Float) -> Double
}

/// Backfills a few existing pages and states at a time. No inference occurs during the schema upgrade or in a
/// SQLite transaction. The caller owns lifecycle and pacing, and only starts this while Page Memory is enabled.
public struct PageMemorySemanticBackfill: Sendable {
    public struct Cursor: Sendable, Equatable {
        var pageID: String?
        var stateID: String?
        public init() {}
    }

    private let store: BoazStore
    private let model: any PageMemorySemanticEmbedding

    public init(store: BoazStore, model: any PageMemorySemanticEmbedding) {
        self.store = store
        self.model = model
    }

    /// Nil means both tables were exhausted for this traversal. A nil embedding is not marked finished; a future
    /// traversal can retry it. Per-row errors abort the current batch before any records are written.
    public func batch(after cursor: Cursor = Cursor(), limit: Int = 8) async throws -> Cursor? {
        let limit = min(max(limit, 1), 16)
        let version = model.version
        guard !version.isEmpty, model.dimensions > 0 else { return nil }
        let pages = try await pending(.page, after: cursor.pageID, version: version, limit: limit)
        let states = try await pending(.state, after: cursor.stateID, version: version, limit: limit)
        guard !pages.isEmpty || !states.isEmpty else { return nil }

        let model = self.model
        let inference = Task.detached(priority: .utility) {
            var result: [Update] = []
            for row in pages + states {
                try Task.checkCancellation()
                guard let vector = try model.embed(row.title + "\n" + row.text, as: .passage),
                      vector.count == model.dimensions, vector.allSatisfy(\.isFinite),
                      vector.contains(where: { $0 != 0 }) else { continue }
                result.append(Update(snapshot: row, vector: PageMemoryRetrieval.encode(vector)))
            }
            return result
        }
        let updates = try await withTaskCancellationHandler(operation: { try await inference.value },
                                                           onCancel: { inference.cancel() })
        try Task.checkCancellation()
        if !updates.isEmpty {
            try await store.writer.write { db in
                for update in updates {
                    let row = update.snapshot
                    // A page may be overwritten or forgotten while inference runs. Only update the same row,
                    // source text and title; don't restore a forgotten row or attach a vector to newer text.
                    try db.execute(sql: """
                        UPDATE \(row.table.rawValue)
                        SET semanticVersion = ?, semanticVector = ?
                        WHERE id = ? AND title = ? AND \(row.table.sourceColumn) = ?
                            AND (semanticVersion IS NULL OR semanticVersion != ? OR semanticVector IS NULL)
                        """, arguments: [version, update.vector, row.id, row.title, row.originalText, version])
                }
            }
        }
        var next = cursor
        if let last = pages.last { next.pageID = last.id }
        if let last = states.last { next.stateID = last.id }
        return next
    }

    private enum Table: String, Sendable {
        case page = "pageMemory"
        case state = "pageMemoryState"
        var sourceColumn: String { self == .page ? "text" : "summary" }
    }

    private struct Snapshot: Sendable {
        let table: Table
        let id: String
        let title: String
        let originalText: String
        var text: String { table == .page ? String(originalText.prefix(1_000)) : originalText }
    }

    private struct Update: Sendable {
        let snapshot: Snapshot
        let vector: Data
    }

    private func pending(_ table: Table, after id: String?, version: String, limit: Int) async throws -> [Snapshot] {
        try await store.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, title, \(table.sourceColumn) AS sourceText FROM \(table.rawValue)
                WHERE id > ? AND profileID != ?
                    AND (semanticVersion IS NULL OR semanticVersion != ? OR semanticVector IS NULL)
                ORDER BY id LIMIT ?
                """, arguments: [id ?? "", PageMemoryPolicy.privateProfileID, version, limit])
                .map { Snapshot(table: table, id: $0["id"], title: $0["title"], originalText: $0["sourceText"]) }
        }
    }
}
