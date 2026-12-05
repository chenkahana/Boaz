import AppKit

@MainActor
func revealWindowForQuit(_ window: NSWindow) {
    guard window.isVisible || window.isMiniaturized else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    guard !window.isOnActiveSpace else { return }

    // Respect an explicit Spaces policy. A window cannot both join all Spaces and move on activation.
    let needsMove = window.collectionBehavior.intersection([.moveToActiveSpace, .canJoinAllSpaces]).isEmpty
    if needsMove { window.collectionBehavior.insert(.moveToActiveSpace) }
    defer {
        if needsMove { window.collectionBehavior.remove(.moveToActiveSpace) }
    }
    window.orderOut(nil)
    window.orderFrontRegardless()
}
