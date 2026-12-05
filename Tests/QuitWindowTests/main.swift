// On an isolated Mac, compile alongside Apps/macOS/Engine/QuitWindow.swift and run.
import AppKit

@MainActor
private final class TestWindow: NSWindow {
    var visible = true
    var minimized = false
    var activeSpace = false
    var actions: [String] = []
    var behaviorAtFront: CollectionBehavior?

    override var isVisible: Bool { visible }
    override var isMiniaturized: Bool { minimized }
    override var isOnActiveSpace: Bool { activeSpace }
    override func deminiaturize(_ sender: Any?) {
        minimized = false
        visible = true
        actions.append("restore")
    }
    override func orderOut(_ sender: Any?) { actions.append("out") }
    override func orderFrontRegardless() {
        behaviorAtFront = collectionBehavior
        actions.append("front")
    }
}

@MainActor
private func check(_ policy: NSWindow.CollectionBehavior, visible: Bool = true,
                   minimized: Bool = false, active: Bool = false, actions: [String]) {
    let window = TestWindow(contentRect: .zero, styleMask: [.titled, .miniaturizable],
                            backing: .buffered, defer: true)
    window.visible = visible
    window.minimized = minimized
    window.activeSpace = active
    let original = policy.union(.managed)
    window.collectionBehavior = original
    revealWindowForQuit(window)
    precondition(window.actions == actions)
    if actions.contains("front") {
        let expected = policy.isEmpty ? original.union(.moveToActiveSpace) : original
        precondition(window.behaviorAtFront == expected)
    }
    precondition(window.collectionBehavior == original)
}

_ = NSApplication.shared
check([], active: true, actions: [])
check([], visible: false, actions: [])
check([], actions: ["out", "front"])
check(.moveToActiveSpace, actions: ["out", "front"])
check(.canJoinAllSpaces, visible: false, minimized: true, actions: ["restore", "out", "front"])
check([], visible: false, minimized: true, active: true, actions: ["restore"])
print("6 quit window cases passed")
