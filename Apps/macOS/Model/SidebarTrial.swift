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

    /// The old design, whole, or with only this part of it as in the new one (`oldrole`).
    nonisolated static func old(_ part: String) -> Bool { name.hasPrefix("old") && name != "old" + part }

    private static var askers: [String: [String]] = [:]
    /// Who asks: the first few different ways here.
    static func asked(_ what: String) {
        guard traces, askers[what, default: []].count < 3 else { return }
        let stack = Thread.callStackSymbols.dropFirst(2).prefix(14).map { line in
            String(line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ").prefix(70))
        }.joined(separator: " < ")
        if !askers[what, default: []].contains(stack) { askers[what, default: []].append(stack) }
    }

    static func gaps() -> String {
        let long = calls.indices.dropFirst().count { calls[$0].at - calls[$0 - 1].at > 0.8 }
        return "\(calls.count) calls, \(long) silences" + askers.sorted { $0.key < $1.key }.map { what, stacks in
            " ## \(what): " + stacks.joined(separator: " || ")
        }.joined()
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
