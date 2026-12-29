import AppKit

/// UI test mode only: `-BoazUITestRotor Today` walks that VoiceOver rotor as VoiceOver does, item by item, to its end and
/// presses the last one. XCUITest can't use a rotor. `sidebar.switchSpace`'s value then says what it found.
@MainActor @Observable final class UITestRotor {
    static let shared = UITestRotor()
    static let name = UITestMode.isActive ? UserDefaults.standard.string(forKey: "BoazUITestRotor") : nil
    /// `-BoazUITestNames YES`: every element an accessibility client can walk to that has no name.
    static let names = UITestMode.isActive && UserDefaults.standard.bool(forKey: "BoazUITestNames")
    /// `-BoazUITestClicks YES`: what each right click landed on.
    static let clicks = UITestMode.isActive && UserDefaults.standard.bool(forKey: "BoazUITestClicks")
    static let probes = name != nil || names || clicks || SidebarTrial.traces
    private(set) var result = ""
    var shown: String { SidebarTrial.traces ? SidebarTrial.gaps() : result }
    private var monitor: Any?

    private func watchClicks() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            self?.note(event)
            return event
        }
    }

    private func note(_ event: NSEvent) {
        guard let window = event.window, let content = window.contentView else { result = "no window"; return }
        let hit = content.superview?.hitTest(event.locationInWindow)
        var chain: [String] = []
        var view = hit
        while let next = view, chain.count < 7 { chain.append(String("\(type(of: next))".prefix(40))); view = next.superview }
        result = "at \(event.locationInWindow) in \(type(of: window)) key \(window.isKeyWindow) sheet \(window.attachedSheet != nil) "
            + "menu \(hit?.menu(for: event).map { "\($0.items.count) items" } ?? "none") hit \(chain.joined(separator: "<"))"
    }

    func run() async {
        if Self.clicks { return watchClicks() }
        while Self.names, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let found = NSApp.windows.filter(\.isVisible).flatMap { unnamed(in: $0) }.joined(separator: " | ")
            if found != result { result = found }
        }
        guard let name = Self.name else { return }
        for _ in 0..<60 where result.isEmpty {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            for window in NSApp.windows where result.isEmpty { result = walk(name, from: window) }
        }
        if result.isEmpty { result = "No \(name) rotor" }
    }

    private func walk(_ name: String, from window: NSWindow) -> String {
        var waiting = [window.contentView].compactMap { $0 }
        while let view = waiting.popLast() {
            if let rotor = view.accessibilityCustomRotors().first(where: { $0.label == name }) { return follow(rotor) }
            waiting += view.subviews
        }
        return ""
    }

    private func follow(_ rotor: NSAccessibilityCustomRotor) -> String {
        let search = NSAccessibilityCustomRotor.SearchParameters()
        search.searchDirection = .next
        var labels: [String] = []
        var last: (any NSAccessibilityProtocol)?
        while labels.count < 1000, let found = rotor.itemSearchDelegate?.rotor(rotor, resultFor: search) {
            guard let target = found.targetElement as? any NSAccessibilityProtocol else {
                return "\(labels.count) landed, then nothing to land on for \(found.customLabel ?? "an unnamed item")"
            }
            guard let label = target.accessibilityLabel(), !label.isEmpty else {
                return "\(labels.count) landed, then an unnamed \(described(target, depth: 4))"
            }
            labels.append(label)
            last = target
            search.currentItem = found
        }
        guard let last else { return "" }
        let pressed = last.accessibilityPerformPress()
        return "\(Set(labels).count) landed, last \(labels.last ?? ""), pressed \(pressed), \(type(of: last))"
    }

    private func described(_ element: Any, depth: Int) -> String {
        guard let node = element as? any NSAccessibilityProtocol else { return "[not accessible \(type(of: element))]" }
        let children = node.accessibilityChildren() ?? []
        let inside = depth == 0 ? "" : children.prefix(4).map { described($0, depth: depth - 1) }.joined(separator: ", ")
        return "\(type(of: element)) \(node.accessibilityRole()?.rawValue ?? "no role") '\(node.accessibilityLabel() ?? "")' (\(inside))"
    }

    /// By key, as SwiftUI's own elements don't cast to the protocol.
    private func read(_ node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }

    private func unnamed(in window: NSWindow) -> [String] {
        var found: [String] = []
        var seen = Set<ObjectIdentifier>()
        var waiting: [(NSObject, String)] = [(window, "")]
        while let (node, path) = waiting.popLast(), seen.count < 3000 {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            let role = "\(read(node, "accessibilityRole") ?? "none")"
            let named = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
                .contains { !"\(read(node, $0) ?? "")".isEmpty }
            let here = "\(path)>\(type(of: node))".suffix(160)
            if !named { found.append("\(role) \(read(node, "accessibilityFrame") ?? "") \(here)") }
            for key in ["accessibilityChildren", "accessibilityRows", "accessibilityColumns", "accessibilityVisibleChildren",
                        "accessibilityContents"] {
                let more = (read(node, key) as? [Any] ?? []).compactMap { $0 as? NSObject }
                waiting += more.map { ($0, "\(here)/\(key.dropFirst(13).prefix(4))") }
            }
        }
        return found
    }
}
