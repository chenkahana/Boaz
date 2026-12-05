/// The switcher and the global status pill share the top-trailing corner in unfolded landscape.
public enum DuoLandscapeOverlay {
    public static func showsStatusPill(isUnfoldedLandscape: Bool, tabSwitcherOpen: Bool) -> Bool {
        isUnfoldedLandscape && !tabSwitcherOpen
    }
}
