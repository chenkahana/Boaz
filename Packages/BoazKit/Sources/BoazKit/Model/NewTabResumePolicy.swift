import Foundation

/// Adds reasons to an existing list. It neither finds new tabs nor changes the order or selection.
public enum NewTabResumePolicy {
    public struct Context: Equatable, Sendable {
        public let windowID: UUID
        public let sessionID: UUID
        public let spaceID: String
        public let profileID: String
        public let activeTabID: String?

        /// Start from the current regular window's own new-tab command session, never from a shared sidebar or Ask.
        public init?(windowID: UUID, sessionID: UUID, spaceID: String?, profileID: String?, activeTabID: String?,
                     isRegularUntypedNewTab: Bool) {
            guard isRegularUntypedNewTab, let spaceID, !spaceID.isEmpty, let profileID, !profileID.isEmpty else {
                return nil
            }
            self.windowID = windowID
            self.sessionID = sessionID
            self.spaceID = spaceID
            self.profileID = profileID
            self.activeTabID = activeTabID
        }
    }

    public struct Candidate: Sendable {
        public let tabID: String
        public let spaceID: String?
        public let profileID: String
        public let url: URL?
        public let hasResidentPage: Bool

        public init(tabID: String, spaceID: String?, profileID: String, url: URL?, hasResidentPage: Bool) {
            self.tabID = tabID
            self.spaceID = spaceID
            self.profileID = profileID
            self.url = url
            self.hasResidentPage = hasResidentPage
        }
    }

    public struct Reason: Equatable, Sendable {
        public let tabID: String
        fileprivate let url: URL
        fileprivate let context: Context
    }

    /// `existingRows` must be the ordinary command bar's existing tab rows in display order.
    /// It is not evaluated outside the eligible blank-query command.
    public static func reasons(in context: Context?, existingRows: () -> [Candidate]) -> [Reason] {
        guard let context else { return [] }
        var reasons: [Reason] = []
        var seen = Set<Substring>()
        for candidate in existingRows() {
            guard let url = eligibleURL(candidate, in: context),
                  seen.insert(url.absoluteString.prefix { $0 != "#" }).inserted else { continue }
            reasons.append(Reason(tabID: candidate.tabID, url: url, context: context))
            if reasons.count == 3 { break }
        }
        return reasons
    }

    /// A reason is allowed to activate only its original, still eligible tab. Do not substitute a URL match.
    /// Do not resolve the tab until the window, command session, Space and profile all match.
    public static func canActivate(_ reason: Reason, in current: Context?, resolve: (String) -> Candidate?) -> Bool {
        guard let current, current == reason.context,
              let tab = resolve(reason.tabID), tab.tabID == reason.tabID else { return false }
        return eligibleURL(tab, in: current) == reason.url
    }

    private static func eligibleURL(_ candidate: Candidate, in context: Context) -> URL? {
        guard candidate.spaceID == context.spaceID, candidate.profileID == context.profileID,
              candidate.tabID != context.activeTabID, candidate.hasResidentPage,
              let url = candidate.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }
}
