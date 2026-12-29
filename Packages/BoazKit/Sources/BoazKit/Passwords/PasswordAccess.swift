import Foundation

/// The one way to a saved password outside BoazKit: the device's owner is asked first. `SavedPasswords.password(for:)`
/// is BoazKit's own, so a new caller can't go around it.
@MainActor
public struct PasswordAccess {
    /// The owner unlocked the whole list, and picks from it without being asked again.
    public struct Unlocked {
        fileprivate let read: (SavedPassword) throws -> String
        public func password(for entry: SavedPassword) throws -> String { try read(entry) }
    }

    private let owner: any DeviceOwnerAuthenticating
    private let read: (SavedPassword) throws -> String

    public init(owner: any DeviceOwnerAuthenticating) {
        self.init(owner: owner, read: { try SavedPasswords.password(for: $0) })
    }

    init(owner: any DeviceOwnerAuthenticating, read: @escaping (SavedPassword) throws -> String) {
        self.owner = owner
        self.read = read
    }

    /// The password to fill in at its site. Nil when the owner says no.
    public func fill(_ entry: SavedPassword) async throws -> String? {
        guard await owner.authenticate("fill your password for \(entry.site)") else { return nil }
        return try read(entry)
    }

    /// The AutoFill list: one question for the list and the pick from it. Nil when the owner says no.
    public func unlock() async -> Unlocked? {
        await owner.authenticate("show your saved passwords") ? Unlocked(read: read) : nil
    }

    /// Whether this is the password already saved, for the offer to save. Asks nothing, and tells only that.
    public nonisolated static func isSaved(_ password: String, for entry: SavedPassword) -> Bool {
        (try? SavedPasswords.password(for: entry)) == password
    }
}
