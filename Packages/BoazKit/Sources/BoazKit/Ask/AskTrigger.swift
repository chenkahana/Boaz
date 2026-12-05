import Foundation

/// The iPhone bar's way into Ask (PLAN-23): a second "." typed right after a first one, in an otherwise empty field.
public enum AskTrigger {
    /// Whether the edit from `old` to `new` enters Ask: the field held exactly "." and now holds exactly "..", so one
    /// "." was typed. A paste of "..", or text that only contains ".." ("../notes", "version 2..3"), searches as
    /// usual. Never while AI features are hidden or the tab is private: there, ".." is plain text.
    public static func enters(from old: String, to new: String, aiFeaturesShown: Bool, isPrivate: Bool) -> Bool {
        aiFeaturesShown && !isPrivate && old == "." && new == ".."
    }
}
