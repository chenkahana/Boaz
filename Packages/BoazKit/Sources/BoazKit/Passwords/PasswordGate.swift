import Foundation

/// Whoever can ask for Touch ID, Face ID or the device's passcode. A test answers in its place.
public protocol DeviceOwnerAuthenticating: Sendable {
    @MainActor func authenticate(_ reason: String) async -> Bool
}

/// Settings › Passwords' lock: opening the list asks for the device's owner, showing a password asks again, and the
/// page locks by itself.
@MainActor
public final class PasswordGate {
    /// How long a password's row can be shown again without asking.
    public static let lease: TimeInterval = 60
    /// How long the open page can be left alone.
    public static let idle: TimeInterval = 120

    private let owner: any DeviceOwnerAuthenticating
    private let read: (SavedPassword) throws -> String
    private let now: () -> Date
    private var pass: (id: SavedPassword.ID, until: Date)?
    private var used: Date
    /// Goes up with each lock: an answer to a question from before it opens nothing.
    private var locks = 0
    /// The system's own prompt is up. It can take the app's place in front, which isn't leaving the app.
    public private(set) var isAsking = false

    public convenience init(owner: any DeviceOwnerAuthenticating) {
        self.init(owner: owner, read: { try SavedPasswords.password(for: $0) }, now: { Date() })
    }

    init(owner: any DeviceOwnerAuthenticating, read: @escaping (SavedPassword) throws -> String, now: @escaping () -> Date) {
        self.owner = owner
        self.read = read
        self.now = now
        used = now()
    }

    /// The page's list, which has no passwords in it.
    public func open() async -> Bool { await ask("show your saved passwords") }

    /// One sign-in's password: free for `lease` after it was last allowed, for that sign-in only. Nil when refused.
    public func reveal(_ entry: SavedPassword) async throws -> String? {
        touch()
        if let pass, pass.id == entry.id, now() < pass.until { return try read(entry) }
        pass = nil
        guard await ask("show your password for \(entry.site)") else { return nil }
        pass = (entry.id, now().addingTimeInterval(Self.lease))
        return try read(entry)
    }

    /// The page was used. Too late once its time is up: it locks.
    public func touch() { if timeLeft > 0 { used = now() } }

    /// Until the page locks by itself. Zero or less: now.
    public var timeLeft: TimeInterval { used.addingTimeInterval(Self.idle).timeIntervalSince(now()) }

    public func lock() {
        locks += 1
        pass = nil
    }

    private func ask(_ reason: String) async -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        let before = locks
        let allowed = await owner.authenticate(reason)
        isAsking = false
        guard allowed, locks == before else { return false }
        used = now()
        return true
    }
}
