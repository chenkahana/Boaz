import AppKit
import ObjectiveC

/// Diagnostic only: `-BoazUITestTrial <name>` closes one way to the table's own row views at a time.
enum SidebarTrial {
    nonisolated static let name = UserDefaults.standard.string(forKey: "BoazUITestTrial") ?? ""
    private static var started = false
    /// `-BoazUITestTrace YES`: what accessibility asked just before and after each silence.
    static let traces = UserDefaults.standard.bool(forKey: "BoazUITestTrace")
    private static var calls: [(at: TimeInterval, what: String)] = []

    static func note(_ call: String, _ of: String) {
        guard traces, calls.count < 200_000 else { return }
        calls.append((ProcessInfo.processInfo.systemUptime, "\(call) of \(of)"))
    }

    static func gaps() -> String {
        let found = calls.indices.dropFirst().filter { calls[$0].at - calls[$0 - 1].at > 0.8 }.suffix(12)
        return "\(calls.count) calls; " + found.map { next in
            let before = calls[max(next - 3, 0)..<next].map { $0.what }.joined(separator: ", ")
            return "[\(before)] \(String(format: "%.1f", calls[next].at - calls[next - 1].at)) s [\(calls[next].what)]"
        }.joined(separator: " ")
    }

    static func start(table: AnyClass, cell: AnyClass) {
        guard !started else { return }
        started = true
        let nothing: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
        if name == "rowsnil" {
            for selector in ["accessibilityRows", "accessibilityVisibleRows", "accessibilitySelectedRows", "accessibilityColumns",
                             "accessibilityVisibleColumns", "accessibilitySelectedColumns", "accessibilityVisibleCells",
                             "accessibilitySelectedCells", "accessibilityVisibleChildren", "accessibilitySelectedChildren",
                             "accessibilityContents", "accessibilityHeader", "accessibilityRowHeaderUIElements",
                             "accessibilityColumnHeaderUIElements"] {
                class_replaceMethod(table, NSSelectorFromString(selector), imp_implementationWithBlock(nothing), "@@:")
            }
        }
        if name == "cellhit" {
            let up: @convention(block) (NSView, NSPoint) -> AnyObject? = { view, point in
                var above = view.superview
                while let next = above, !(next is NSTableView) { above = next.superview }
                return above?.accessibilityHitTest(point) as AnyObject?
            }
            class_replaceMethod(cell, NSSelectorFromString("accessibilityHitTest:"), imp_implementationWithBlock(up), "@@:{CGPoint=dd}")
        }
    }
}
