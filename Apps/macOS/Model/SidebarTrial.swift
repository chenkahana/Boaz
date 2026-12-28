import AppKit
import ObjectiveC

/// Diagnostic only: `-BoazUITestTrial <name>` closes one way to the table's own row views at a time.
enum SidebarTrial {
    nonisolated static let name = UserDefaults.standard.string(forKey: "BoazUITestTrial") ?? ""
    private static var started = false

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
