// Compile with DuoLandscapeOverlay.swift; exercise the same policy the actual RootView calls.
func visible(_ landscape: Bool, _ switcher: Bool) -> Bool {
    DuoLandscapeOverlay.showsStatusPill(isUnfoldedLandscape: landscape, tabSwitcherOpen: switcher)
}
precondition(visible(true, false))      // Reading.
precondition(!visible(true, true))      // The corner belongs to Done.
precondition(visible(true, false))      // Restore after Done.
precondition(!visible(false, false))    // Folded, portrait or split layout.
precondition(!visible(false, true))     // No change in those layouts.
precondition(!visible(true, true))      // Rotate flat to landscape with switcher already open.
print("Duo landscape overlay: six policy checks passed")
