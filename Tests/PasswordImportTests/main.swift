// Compile with PasswordImportBatch.swift. In-memory fake writer: no passwords, files, Keychain or network.
var writes: [Int] = []
var snapshots: [PasswordImportBatch.Progress] = []
let completed = PasswordImportBatch.run([1, 2, 3], cancelled: { false }, write: {
    writes.append($0)
    switch $0 { case 1: return .added; case 2: return .updated; default: return .unchanged }
}, report: { snapshots.append($0) })
precondition(writes == [1, 2, 3])
precondition(snapshots.map(\.processed) == [0, 1, 2, 3])
precondition(completed.progress?.fraction == 1)
precondition(completed.progress?.added == 1 && completed.progress?.updated == 1)

writes = []
let cancelled = PasswordImportBatch.run([1, 2, 3], cancelled: { writes.count == 1 }, write: {
    writes.append($0); return .added
}, report: { _ in })
guard case .cancelled(let partial) = cancelled else { fatalError("Cancellation must report partial writes") }
precondition(writes == [1] && partial.changed == 1 && partial.processed == 1)

writes = []
let refused = PasswordImportBatch.run([1], cancelled: { true }, write: {
    writes.append($0); return .added
}, report: { _ in })
guard case .cancelled(let none) = refused else { fatalError("Cancellation must precede the first write") }
precondition(writes.isEmpty && none.fraction == 0)

enum FixtureError: Error { case refused }
let failed = PasswordImportBatch.run([1, 2, 3], cancelled: { false }, write: {
    if $0 == 2 { throw FixtureError.refused }
    return .updated
}, report: { _ in })
guard case .writeFailed(let partialFailure) = failed else { fatalError("Failed write must be reported") }
precondition(partialFailure.processed == 1 && partialFailure.updated == 1)

let empty = PasswordImportBatch.run([Int](), cancelled: { false }, write: { _ in fatalError("No rows") }, report: { _ in })
precondition(empty.progress?.total == 0 && empty.progress?.fraction == 0)
print("Password import: eight assertions passed (no Keychain)")
