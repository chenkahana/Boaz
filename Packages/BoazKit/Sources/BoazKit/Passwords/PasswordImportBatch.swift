/// Counts real import work. Cancelling stops before the next row; it cannot roll back Keychain writes that finished.
public enum PasswordImportBatch {
    public enum Change { case added, updated, unchanged }

    public struct Progress: Equatable, Sendable {
        public let total: Int
        /// The file's rows that hold no website password.
        public let skipped: Int
        public fileprivate(set) var processed = 0
        public fileprivate(set) var added = 0
        public fileprivate(set) var updated = 0
        public var changed: Int { added + updated }
        public var fraction: Double { total > 0 ? Double(processed) / Double(total) : 0 }
    }

    public enum Result: Equatable, Sendable {
        case completed(Progress), cancelled(Progress), writeFailed(Progress), unreadableFile

        public var progress: Progress? {
            switch self {
            case .completed(let p), .cancelled(let p), .writeFailed(let p): p
            case .unreadableFile: nil
            }
        }
    }

    /// The writer is injected so cancellation, partial failure and progress can be tested without touching Keychain.
    public static func run<Item>(_ items: [Item], skipped: Int = 0, cancelled: () -> Bool, write: (Item) throws -> Change,
                                 report: (Progress) -> Void) -> Result {
        var progress = Progress(total: items.count, skipped: skipped)
        report(progress)
        if cancelled() { return .cancelled(progress) }
        for item in items {
            if cancelled() { return .cancelled(progress) }
            do {
                switch try write(item) {
                case .added: progress.added += 1
                case .updated: progress.updated += 1
                case .unchanged: break
                }
            } catch {
                return .writeFailed(progress)
            }
            progress.processed += 1
            report(progress)
        }
        return .completed(progress)
    }
}
