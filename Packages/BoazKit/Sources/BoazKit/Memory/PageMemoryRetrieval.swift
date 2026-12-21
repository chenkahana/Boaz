import Accelerate
import Foundation
import GRDB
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

/// Whether `PageMemoryRetrieval.remember` found this page's content unchanged (nothing to re-summarize) or stored
/// new text under a new `contentHash` (worth summarizing again).
public enum PageMemoryRememberResult: Sendable, Equatable {
    case unchanged
    case stored(contentHash: String)
}

public struct PageMemoryHit: Sendable, Hashable {
    public let page: PageMemory   // vector stripped
    public let score: Double
    public let snippet: String    // ~320 chars around the passage richest in query terms, else the lead
}

public struct PageStateHit: Sendable, Hashable {
    public let state: PageMemoryState   // vector stripped
    public let score: Double
}

/// All page-memory writes go through here, so the in-memory vector cache stays right.
public actor PageMemoryRetrieval {
    private let store: BoazStore
    private let embedder: any SentenceEmbedder
    private var semanticEmbedder: (any PageMemorySemanticEmbedding)?
    /// Per (profileID or every profile, language), invalidated by `remember`, `forget*` and `purge`.
    private var vectorCache: [String: [(id: String, vector: [Float])]] = [:]
    /// Bumped on every invalidation; guards against a read that awaited the store caching a stale snapshot
    /// (actor reentrancy — see the vector-cache section below).
    private var generation = 0
    /// Bumped by each `forget*`, before it deletes. A `remember` told the count its caller read first writes nothing
    /// once a forget started since, even one that ran while `remember` awaited the store (actor reentrancy).
    public private(set) var forgetCount = 0
    /// This device's `Device.id`: its states become its synced entries (`BoazStore.syncPageSummary`), and its own
    /// entries are never copied in. Nil syncs nothing (tests).
    public nonisolated let deviceID: String?

    public init(store: BoazStore, embedder: any SentenceEmbedder = NLSentenceEmbedder(), deviceID: String? = nil,
                semanticEmbedder: (any PageMemorySemanticEmbedding)? = nil) {
        self.store = store
        self.embedder = embedder
        self.semanticEmbedder = semanticEmbedder
        self.deviceID = deviceID
    }

    /// Hash → skip re-embedding if the text is unchanged; embed title + lead(1_000) otherwise. Returns whether the
    /// content was new, so a caller can re-summarize only then.
    @discardableResult
    public func remember(profileID: String, spaceID: String?, url: URL, title: String, host: String,
                         text: String, at date: Date = .now,
                         unlessForgottenSince expected: Int? = nil) async throws -> PageMemoryRememberResult {
        let excerpt = String(text.prefix(PageMemoryPolicy.maxExcerpt))
        let hash = PageMemory.contentHash(excerpt)
        let normalizedURL = BoazStore.normalizedPageURL(url)
        let existing = try await store.pageMemoryRow(profileID: profileID, url: normalizedURL)
        if let expected, expected != forgetCount { return .unchanged }
        if let existing, existing.contentHash == hash {
            // Unchanged text: no re-extraction needed, but `capturedAt`, `spaceID` and `title` still need to move
            // forward with this visit, or the 24 h recapture gate stays stuck on the first capture forever, and a
            // page moved to another space keeps its old tag.
            try await store.refreshPageMemory(profileID: profileID, url: normalizedURL, spaceID: spaceID,
                                              title: title, at: date)
            if semanticEmbedder != nil && existing.title != title { invalidateAll() }
            return .unchanged
        }
        let embedInput = title + "\n" + String(excerpt.prefix(1_000))
        let embedded = embedder.embed(embedInput)
        var page = PageMemory(
            id: existing?.id ?? UUID().uuidString, profileID: profileID, spaceID: spaceID, url: normalizedURL,
            host: host, title: title, text: excerpt, contentHash: hash, language: embedded?.language,
            vector: embedded.map { Self.encode($0.vector) }, capturedAt: date, lastVisitedAt: date)
        (page.semanticVersion, page.semanticVector) = semanticPassage(embedInput)
        try await store.rememberPage(page)
        if semanticEmbedder != nil { invalidateAll() }
        if let language = embedded?.language { invalidate(profileID: profileID, language: language) }
        if let oldLanguage = existing?.language, oldLanguage != embedded?.language {
            invalidate(profileID: profileID, language: oldLanguage)
        }
        return .stored(contentHash: hash)
    }

    /// `profileID` nil searches every profile but Incognito.
    public func search(_ query: String, profileID: String?, preferSpaceID: String?,
                       limit: Int = 5, now: Date = .now) async throws -> [PageMemoryHit] {
        let terms = Self.terms(from: query)
        guard !terms.isEmpty else { return [] }

        var byID: [String: PageMemory] = [:]
        for page in try await store.pageMemoryCandidates(profileID: profileID, terms: terms, limit: 200) {
            byID[page.id] = page
        }

        let queryEmbedding = embedder.embed(query)
        // Cosine for every candidate vector, not just the top 50: the top 50 is only used below to pull in extra
        // candidates the LIKE prefilter missed. A LIKE hit outside that cut still gets its real cosine, never 0.
        var cosineByID: [String: Double] = [:]
        var hasUsableEmbedding = false
        if let queryEmbedding {
            let candidateVectors = try await vectors(profileID: profileID, language: queryEmbedding.language)
            if !candidateVectors.isEmpty {
                hasUsableEmbedding = true
                for (id, vector) in candidateVectors {
                    let cos = Self.cosineSimilarity(vector, queryEmbedding.vector)
                    cosineByID[id] = cos.isFinite ? Double(max(0, min(1, cos))) : 0
                }
                let topIDs = candidateVectors
                    .map { (id: $0.id, cos: cosineByID[$0.id] ?? 0) }
                    .sorted { $0.cos > $1.cos }
                    .prefix(50)
                    .map(\.id)
                let missingIDs = topIDs.filter { byID[$0] == nil }
                if !missingIDs.isEmpty {
                    for page in try await store.pageMemory(ids: missingIDs, profileID: profileID) { byID[page.id] = page }
                }
            }
            // Else: the query embedded, but there are no stored vectors in that language (e.g. the recognizer
            // misdetected a short query's language). Fall through to the keyword-only formula below, the same as
            // a query with no embedding at all, rather than scoring every candidate's cosine as 0.
        }

        let semantic = try await semanticScores(query, profileID: profileID, states: false)
        let semanticIDs = semantic.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(50).map(\.key).filter { byID[$0] == nil }
        for page in try await store.pageMemory(ids: semanticIDs, profileID: profileID) { byID[page.id] = page }

        let hits: [PageMemoryHit] = byID.values.compactMap { page in
            let kw = Self.keywordScore(page: page, terms: terms)
            let cos = cosineByID[page.id] ?? 0
            let ageDays = max(0, now.timeIntervalSince(page.lastVisitedAt)) / 86_400
            let recency = 0.10 * exp(-ageDays / 30)
            let spaceBoost = (preferSpaceID != nil && page.spaceID == preferSpaceID) ? 0.05 : 0.0
            let legacy = hasUsableEmbedding ? 0.55 * cos + 0.45 * kw : kw
            let semanticRank = semantic[page.id].map { 0.55 * $0 + 0.45 * kw } ?? 0
            let score = max(legacy, semanticRank) + recency + spaceBoost
            guard score >= 0.15 else { return nil }
            return PageMemoryHit(page: Self.stripVector(page), score: score, snippet: Self.snippet(for: page, terms: terms))
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// The passage of the remembered page at `url` richest in `query`'s words, as a search hit's snippet: a
    /// follow-up about a page an earlier answer named ("what are its ingredients?") reads it even when the search
    /// ranks other pages first. Nil when the page isn't remembered or the query has no words. `profileID` nil reads
    /// the page in any profile but Incognito.
    public func passage(of url: URL, profileID: String?, query: String) async throws -> String? {
        let terms = Self.terms(from: query)
        guard !terms.isEmpty, let page = try await store.pageMemoryRow(profileID: profileID, url: url) else { return nil }
        return Self.snippet(for: page, terms: terms)
    }

    // MARK: Page states

    /// The page shows what its latest state showed (`PageMemoryStateFingerprint.isSameState`): that state's
    /// `lastSeenAt` moves to `date` and this returns true, so nothing is summarized. False when it's new content.
    /// With a `deviceID`, the state's synced entry follows (`BoazStore.syncPageSummary`).
    public func touchState(profileID: String, url: URL, fingerprint: PageMemoryStateFingerprint,
                           at date: Date = .now) async throws -> Bool {
        let touched = try await store.touchPageState(profileID: profileID, url: url, fingerprint: fingerprint, at: date)
        if touched { try await syncLatestState(profileID: profileID, url: url, at: date) }
        return touched
    }

    /// Appends a state of the page (its summary, never its text), embedding title + summary. Writes nothing once a
    /// forget started since the caller read `forgetCount` (`expected`), or when the page's latest state is the
    /// same content (then only its `lastSeenAt` moves). Returns whether a state was added.
    @discardableResult
    public func rememberState(profileID: String, spaceID: String?, url: URL, title: String, host: String,
                              summary: String, fingerprint: PageMemoryStateFingerprint, capturedAt: Date,
                              unlessForgottenSince expected: Int? = nil) async throws -> Bool {
        if let expected, expected != forgetCount { return false }
        let embedded = embedder.embed(title + "\n" + summary)
        var state = PageMemoryState(profileID: profileID, spaceID: spaceID, url: url, host: host, title: title,
                                    summary: summary, fingerprint: fingerprint, language: embedded?.language,
                                    vector: embedded.map { Self.encode($0.vector) }, capturedAt: capturedAt)
        (state.semanticVersion, state.semanticVector) = semanticPassage(title + "\n" + summary)
        let added = try await store.appendPageState(state)
        if added && semanticEmbedder != nil { invalidateAll() }
        try await syncLatestState(profileID: profileID, url: url, at: capturedAt)
        return added
    }

    /// Writes this device's entry for the page's latest state (added or just touched), when it syncs at all.
    private func syncLatestState(profileID: String, url: URL, at date: Date) async throws {
        guard let deviceID, let latest = try await store.latestPageState(profileID: profileID, url: url) else { return }
        try await store.syncPageSummary(of: latest, deviceID: deviceID, now: date)
    }

    /// States matching `query`, scored as `search` scores pages (title 3, address 2, summary 1; cosine over the
    /// summaries' embeddings, for the most recently seen `maxVectorsSearched`; recency by `lastSeenAt`). `profileID`
    /// nil searches every profile but Incognito.
    public func searchStates(_ query: String, profileID: String?, limit: Int = 5,
                             now: Date = .now) async throws -> [PageStateHit] {
        let terms = Self.terms(from: query)
        guard !terms.isEmpty else { return [] }
        var byID: [String: PageMemoryState] = [:]
        for state in try await store.pageStateCandidates(profileID: profileID, terms: terms, limit: 200) {
            byID[state.id] = state
        }
        var cosineByID: [String: Double] = [:]
        var hasUsableEmbedding = false
        if let queryEmbedding = embedder.embed(query) {
            let candidateVectors = try await store.pageStateVectors(profileID: profileID,
                                                                    language: queryEmbedding.language)
                .map { (id: $0.id, vector: Self.decode($0.vector)) }
            if !candidateVectors.isEmpty {
                hasUsableEmbedding = true
                for (id, vector) in candidateVectors {
                    let cos = Self.cosineSimilarity(vector, queryEmbedding.vector)
                    cosineByID[id] = cos.isFinite ? Double(max(0, min(1, cos))) : 0
                }
                let topIDs = candidateVectors.map(\.id).sorted { (cosineByID[$0] ?? 0) > (cosineByID[$1] ?? 0) }
                    .prefix(50).filter { byID[$0] == nil }
                for state in try await store.pageStates(ids: Array(topIDs), profileID: profileID) {
                    byID[state.id] = state
                }
            }
        }
        let semantic = try await semanticScores(query, profileID: profileID, states: true)
        let semanticIDs = semantic.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(50).map(\.key).filter { byID[$0] == nil }
        for state in try await store.pageStates(ids: semanticIDs, profileID: profileID) { byID[state.id] = state }

        let hits: [PageStateHit] = byID.values.compactMap { state in
            let kw = Self.keywordScore(state: state, terms: terms)
            let cos = cosineByID[state.id] ?? 0
            let ageDays = max(0, now.timeIntervalSince(state.lastSeenAt)) / 86_400
            let recency = 0.10 * exp(-ageDays / 30)
            let legacy = hasUsableEmbedding ? 0.55 * cos + 0.45 * kw : kw
            let semanticRank = semantic[state.id].map { 0.55 * $0 + 0.45 * kw } ?? 0
            let score = max(legacy, semanticRank) + recency
            guard score >= 0.15 else { return nil }
            var state = state
            state.vector = nil
            state.semanticVersion = nil
            state.semanticVector = nil
            return PageStateHit(state: state, score: score)
        }
        return Array(hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.state.lastSeenAt > $1.state.lastSeenAt }
            .prefix(limit))
    }

    /// Forgets, here, the states of pages on a host just added to Never Remember.
    public func forgetStates(onHost host: String) async throws {
        forgetCount += 1
        try await store.forgetPageStates { url in
            !PageMemoryPolicy.shouldCapture(url: url, isPrivate: false, profileID: "", memoryEnabled: true,
                                            aiFeaturesShown: true, excludedHosts: [host])
        }
        invalidateAll()
    }

    // MARK: Forgetting

    public func forget(spaceID: String) async throws {
        forgetCount += 1
        try await store.forgetPageMemory(spaceID: spaceID)
        invalidateAll()
    }

    public func forgetAll() async throws {
        forgetCount += 1
        try await store.forgetAllPageMemory()
        invalidateAll()
    }

    /// Retention for this device's pages and states (`retentionDays`, this device's choice), and for the synced
    /// entries, always at `PageSummaryPolicy.retentionDays` (deleted everywhere once past it).
    public func purge(retentionDays: Int, now: Date = .now) async throws {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        _ = try await store.purgePageMemory(before: cutoff)
        _ = try await store.purgePageStates(before: cutoff)
        _ = try await store.purgePageSummaries(now: now)
        invalidateAll()
    }

    /// Forgets every page read on another device, everywhere (its entries and this device's copies). This device's
    /// own entries stay; without a `deviceID`, every entry goes.
    public func forgetSyncedSummaries() async throws {
        forgetCount += 1
        if let deviceID {
            try await store.forgetPageSummaries(notFrom: deviceID)
        } else {
            try await store.forgetPageSummaries(deviceID: nil)
        }
        invalidateAll()
    }

    /// Forgets the pages read on this device: its states and its own page memory here, and its entries
    /// everywhere. Copies of other devices' pages stay.
    public func forgetPagesReadHere() async throws {
        guard let deviceID else { return }
        forgetCount += 1
        try await store.forgetPagesRead(on: deviceID)
        invalidateAll()
    }

    /// Forgets, everywhere, the synced pages on a host just added to Never Remember.
    public func forgetSyncedSummaries(onHost host: String) async throws {
        forgetCount += 1
        try await store.forgetPageSummaries { summary in
            !PageMemoryPolicy.shouldCapture(url: summary.url, isPrivate: false, profileID: summary.profileID,
                                            memoryEnabled: true, aiFeaturesShown: true, excludedHosts: [host])
        }
        invalidateAll()
    }

    // MARK: Pages read on other devices

    /// Copies other devices' synced entries (`PageSummary`) into page memory, the newest of each page, 200 at a
    /// time, so search finds them from every space. This device's own entries are never copied (`deviceID`), and
    /// one last seen before `cutoff` (this device's own retention) is skipped but stays for the devices that keep
    /// it. One this device wouldn't keep is deleted instead, everywhere: read before `forgottenBefore` (a Forget All
    /// that its upload missed) or on a Never Remember host. One whose profile hasn't reached this device yet waits
    /// (`pageSummariesToProject` leaves it out); a deleted profile's are deleted by `BoazStore.purgePageSummaries`.
    /// A page this device read itself keeps its own row; only its last visit moves. Returns how many rows were
    /// written.
    @discardableResult
    public func ingestSyncedSummaries(cutoff: Date, excludedHosts: Set<String>, forgottenBefore: Date?) async throws -> Int {
        let forgets = forgetCount
        var seen = Set<String>(), written = 0
        defer { if written > 0 { invalidateAll() } }
        while true {
            let batch = try await store.pageSummariesToProject(excludingDeviceID: deviceID, cutoff: cutoff, limit: 200)
                .filter { !seen.contains($0.id) }
            guard !batch.isEmpty, forgets == forgetCount else { return written }
            seen.formUnion(batch.map(\.id))
            var dropped: [String] = []
            for summary in batch {
                guard forgottenBefore.map({ summary.visitedAt >= $0 }) ?? true,
                      PageMemoryPolicy.shouldCapture(url: summary.url, isPrivate: false, profileID: summary.profileID,
                                                     memoryEnabled: true, aiFeaturesShown: true,
                                                     excludedHosts: excludedHosts)
                else { dropped.append(summary.id); continue }
                if try await project(summary, unlessForgottenSince: forgets) { written += 1 }
            }
            guard forgets == forgetCount else { return written }
            if !dropped.isEmpty {
                let ids = dropped
                _ = try await store.writer.write { db in try PageSummary.deleteAll(db, keys: ids) }
            }
        }
    }

    /// Writes one entry's copy (over a copy of another entry of the page), or only moves the last visit of the
    /// page's own row. Re-embeds only new text.
    private func project(_ summary: PageSummary, unlessForgottenSince forgets: Int) async throws -> Bool {
        let existing = try await store.pageMemoryRow(profileID: summary.profileID, url: summary.url)
        let hash = PageMemory.contentHash(summary.summary)
        let needsEmbedding = existing.map {
            $0.syncedSummaryID != nil && ($0.syncedSummaryID != summary.id || $0.contentHash != hash)
        } ?? true
        let embedded = needsEmbedding ? embedder.embed(summary.title + "\n" + summary.summary) : nil
        guard forgets == forgetCount else { return false }
        let host = (summary.url.host(percentEncoded: false) ?? "").lowercased()
        var page = PageMemory(
            id: UUID().uuidString, profileID: summary.profileID, spaceID: nil, url: summary.url,
            host: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, title: summary.title,
            text: summary.summary, contentHash: hash, language: embedded?.language,
            vector: embedded.map { Self.encode($0.vector) }, summary: summary.summary,
            capturedAt: summary.modifiedAt, lastVisitedAt: summary.visitedAt,
            syncedSummaryID: summary.id, sourceDeviceID: summary.deviceID)
        if needsEmbedding { (page.semanticVersion, page.semanticVector) = semanticPassage(summary.title + "\n" + summary.summary) }
        return try await store.writer.write { [page] db in
            // Looked up again inside the write: the page may have been captured here meanwhile.
            guard var row = try PageMemory.filter(Column("profileID") == summary.profileID
                                                  && Column("url") == summary.url.absoluteString).fetchOne(db) else {
                try page.insert(db)
                return true
            }
            if let copied = row.syncedSummaryID, copied != summary.id || row.contentHash != hash {
                guard needsEmbedding else { return false } // Changed since it was read; the next pass re-embeds.
                var copy = page
                copy.id = row.id
                try copy.update(db)
                return true
            }
            guard row.lastVisitedAt < summary.visitedAt else { return false }
            row.lastVisitedAt = summary.visitedAt
            try row.update(db)
            return true
        }
    }

    // MARK: Multilingual embeddings

    /// Optional download becomes active after capture already opened this store, without dropping the library or
    /// replacing the legacy index. A different version is loaded at app startup, not swapped over in-flight work.
    public func attachSemanticModel(_ model: any PageMemorySemanticEmbedding) {
        guard semanticEmbedder == nil else { return }
        semanticEmbedder = model
        invalidateAll()
    }

    /// Call between idle slices; nil means the current traversal is complete. Running the backfill through this
    /// actor keeps cache invalidation with the Page Memory owner without blocking captures during inference.
    public func backfillSemanticVectors(after cursor: PageMemorySemanticBackfill.Cursor = .init()) async throws
        -> PageMemorySemanticBackfill.Cursor? {
        guard let semanticEmbedder else { return nil }
        let next = try await PageMemorySemanticBackfill(store: store, model: semanticEmbedder).batch(after: cursor)
        if next != nil { invalidateAll() }
        return next
    }

    private func semanticPassage(_ text: String) -> (String?, Data?) {
        guard let model = semanticEmbedder, let vector = try? model.embed(text, as: .passage),
              Self.validSemanticVector(vector, dimensions: model.dimensions) else { return (nil, nil) }
        return (model.version, Self.encode(vector))
    }

    private static func validSemanticVector(_ vector: [Float], dimensions: Int) -> Bool {
        vector.count == dimensions && vector.allSatisfy(\.isFinite) && vector.contains { $0 != 0 }
    }

    private func semanticScores(_ text: String, profileID: String?, states: Bool) async throws -> [String: Double] {
        guard let model = semanticEmbedder, let query = try? model.embed(text, as: .query),
              Self.validSemanticVector(query, dimensions: model.dimensions) else { return [:] }
        let key = "semantic|\(states)|\(profileID ?? Self.everyProfileKey)|\(model.version)"
        let candidates: [(id: String, vector: [Float])]
        // Looking up states depends on lastSeenAt even when their content is unchanged, so do not persist a cache
        // across touches of a state. Page vectors have no recency-limited selection.
        if !states, let saved = vectorCache[key] {
            candidates = saved
        } else {
            let beforeRead = generation
            candidates = try await store.semanticPageVectors(profileID: profileID, version: model.version, states: states)
                .map { (id: $0.id, vector: Self.decode($0.vector)) }
            if !states && beforeRead == generation { vectorCache[key] = candidates }
        }
        var scores: [String: Double] = [:]
        for (id, vector) in candidates {
            guard vector.count == query.count else { continue }
            let cos = Self.cosineSimilarity(vector, query)
            guard cos.isFinite else { continue }
            let confidence = model.confidence(forCosine: cos)
            if confidence.isFinite && confidence > 0 { scores[id] = min(1, confidence) }
        }
        return scores
    }

    // MARK: Vector cache
    //
    // `vectors(profileID:language:)` awaits a store read while this actor can run other isolated methods
    // (`remember`, `forget*`, `purge`) to completion in between — actor reentrancy. Without a check, a write that
    // lands during that await could invalidate a key for no reason (nothing was cached yet) or wipe the cache,
    // and then the pending read would cache its now-stale snapshot anyway once it resumes. `generation` is bumped
    // by every invalidation; a read only caches its result if the generation it saw before awaiting is unchanged.

    private func vectors(profileID: String?, language: String) async throws -> [(id: String, vector: [Float])] {
        let key = "\(profileID ?? Self.everyProfileKey)|\(language)"
        if let cached = vectorCache[key] { return cached }
        let generationBeforeRead = generation
        let decoded = try await store.pageMemoryVectors(profileID: profileID, language: language)
            .map { (id: $0.id, vector: Self.decode($0.vector)) }
        if generation == generationBeforeRead {
            vectorCache[key] = decoded
        }
        return decoded
    }

    private func invalidate(profileID: String, language: String) {
        vectorCache.removeValue(forKey: "\(profileID)|\(language)")
        vectorCache.removeValue(forKey: "\(Self.everyProfileKey)|\(language)")
        generation += 1
    }

    /// The cache key of a search over every profile; never a profile id (those are UUIDs or "incognito").
    private static let everyProfileKey = "*"

    private func invalidateAll() {
        vectorCache.removeAll()
        generation += 1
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
        "my", "me", "on", "in", "and", "with", "did", "do", "it", "its", "this",
        "what", "which", "where", "when", "how", "are",
    ]

    /// The words of a query that ranking looks for: lowercased, at least two characters, stopwords dropped.
    public static func terms(from query: String) -> [String] {
        query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopwords.contains($0) }
    }

    /// Title hit 3, url/host hit 2, text or summary hit 1. Divided by 3 × termCount, so it lands in [0, 1].
    static func keywordScore(page: PageMemory, terms: [String]) -> Double {
        guard !terms.isEmpty else { return 0 }
        var hits = 0.0
        for term in terms {
            if page.title.localizedCaseInsensitiveContains(term) { hits += 3 }
            if page.url.absoluteString.localizedCaseInsensitiveContains(term)
                || page.host.localizedCaseInsensitiveContains(term) { hits += 2 }
            if page.text.localizedCaseInsensitiveContains(term)
                || page.summary?.localizedCaseInsensitiveContains(term) == true { hits += 1 }
        }
        return min(1, hits / (3 * Double(terms.count)))
    }

    /// `keywordScore(page:terms:)` for a state: its summary is its text.
    static func keywordScore(state: PageMemoryState, terms: [String]) -> Double {
        guard !terms.isEmpty else { return 0 }
        var hits = 0.0
        for term in terms {
            if state.title.localizedCaseInsensitiveContains(term) { hits += 3 }
            if state.url.absoluteString.localizedCaseInsensitiveContains(term)
                || state.host.localizedCaseInsensitiveContains(term) { hits += 2 }
            if state.summary.localizedCaseInsensitiveContains(term) { hits += 1 }
        }
        return min(1, hits / (3 * Double(terms.count)))
    }

    static let snippetLength = 320

    /// The passage of about `snippetLength` characters that holds the most different query terms (then the most
    /// hits), else the lead. So "the hotel's check-in time" lands on the check-in line, not on the first "hotel".
    static func snippet(for page: PageMemory, terms: [String]) -> String {
        let text = page.text
        var hits: [(range: Range<String.Index>, term: Int)] = []
        for (term, word) in terms.enumerated() {
            var from = text.startIndex
            // A few dozen hits per term are plenty to place the passage, and keep this cheap on long pages.
            for _ in 0..<40 {
                guard let range = text.range(of: word, options: .caseInsensitive, range: from..<text.endIndex) else { break }
                hits.append((range, term))
                from = range.upperBound
            }
        }
        let radius = snippetLength / 2
        var best: (range: Range<String.Index>, terms: Int, hits: Int)?
        for hit in hits {
            let start = text.index(hit.range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(hit.range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
            let inside = hits.filter { $0.range.lowerBound >= start && $0.range.upperBound <= end }
            let distinct = Set(inside.map(\.term)).count
            if best.map({ distinct > $0.terms || (distinct == $0.terms && inside.count > $0.hits) }) ?? true {
                best = (start..<end, distinct, inside.count)
            }
        }
        guard let best else { return String(text.prefix(snippetLength)) }
        return String(text[best.range])
    }

    static func stripVector(_ page: PageMemory) -> PageMemory {
        var page = page
        page.vector = nil
        page.semanticVersion = nil
        page.semanticVector = nil
        return page
    }
}
