import AppKit

/// UI test mode only: `-BoazUITestRotor Today` walks that VoiceOver rotor as VoiceOver does, item by item, to its end and
/// presses the last one. XCUITest can't use a rotor. `sidebar.switchSpace`'s value then says what it found.
@MainActor @Observable final class UITestRotor {
    static let shared = UITestRotor()
    static let name = UITestMode.isActive ? UserDefaults.standard.string(forKey: "BoazUITestRotor") : nil
    private(set) var result = ""

    func run() async {
        guard let name = Self.name else { return }
        for _ in 0..<60 where result.isEmpty {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            for window in NSApp.windows where result.isEmpty { result = walk(name, from: window) }
        }
        if result.isEmpty { result = "No \(name) rotor" }
    }

    private func walk(_ name: String, from window: NSWindow) -> String {
        var waiting: [Any] = [window]
        var seen = 0
        while let next = waiting.popLast(), seen < 20_000 {
            seen += 1
            guard let element = next as? any NSAccessibilityProtocol else { continue }
            if let rotor = element.accessibilityCustomRotors().first(where: { $0.label == name }) { return follow(rotor) }
            waiting += element.accessibilityChildren() ?? []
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
            labels.append(target.accessibilityLabel() ?? "unnamed")
            last = target
            search.currentItem = found
        }
        guard let last else { return "" }
        let pressed = last.accessibilityPerformPress()
        return "\(Set(labels).count) landed, last \(labels.last ?? ""), pressed \(pressed), \(type(of: last))"
    }
}
