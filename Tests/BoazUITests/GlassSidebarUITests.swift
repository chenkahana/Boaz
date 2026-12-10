import XCTest

/// The glass sidebar: a space switch re-tints the whole sidebar, and the header's chevron opens the space switcher.
/// The standard fixture gives Work the Sky palette and Personal the Peach one.
final class GlassSidebarUITests: BoazUITestCase {
    /// The header's Switch Space chevron carries the sidebar's tint as its value in UI test mode.
    private var tint: XCUIElement { element("sidebar.switchSpace") }

    private func tintValue() -> String { tint.value as? String ?? "" }

    private func attach(_ name: String) {
        let screenshot = XCTAttachment(screenshot: sidebar.screenshot())
        screenshot.name = "glass-sidebar-\(name)-\(appearance.rawValue)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSpaceSwitchRetintsTheSidebar() {
        launch()
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        XCTAssertTrue(tint.waitForExistence(timeout: 5), "The sidebar draws no glass tint")
        let work = tintValue()
        XCTAssertFalse(work.isEmpty)
        attach("work")

        sidebar.buttons["Personal"].firstMatch.click()
        XCTAssertTrue(waitForSpace("Personal", timeout: 5), "Didn't switch to Personal")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", work), object: tint)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 3), .completed, "Switching space kept Work's tint")
        attach("personal")

        sidebar.buttons["Work"].firstMatch.click()
        XCTAssertTrue(waitForSpace("Work", timeout: 5))
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", work), object: tint)
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 3), .completed, "Work's tint didn't come back")
    }

    func testChevronOpensTheSpaceSwitcher() {
        launch()
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        let chevron = element("sidebar.switchSpace")
        XCTAssertTrue(chevron.waitForExistence(timeout: 5), "No Switch Space chevron in the header")
        chevron.click()
        let personal = app.buttons["Personal Space"].firstMatch
        XCTAssertTrue(personal.waitForExistence(timeout: 5), "The space switcher didn't open")
        personal.click()
        XCTAssertTrue(waitForSpace("Personal", timeout: 5), "Picking Personal in the switcher didn't switch")
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["sidebar.spaceSwitcher"].firstMatch),
                      "The switcher outlived the space switch")
    }
}
