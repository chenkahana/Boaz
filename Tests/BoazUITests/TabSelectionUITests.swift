import XCTest

/// Several tabs picked in the sidebar as files are in Finder: ⌘-click adds or drops one, ⇧-click picks everything in
/// between. They then close, move and drag together. The `tab-drag` fixture (see `TabDragUITests`).
final class TabSelectionUITests: BoazUITestCase {
    private func row(_ title: String) -> XCUIElement { sidebar.buttons[title].firstMatch }
    private let tabs = ["Tab A", "Tab B", "Tab C", "Tab D"]

    private func today() -> [String] {
        sidebar.buttons.allElementsBoundByIndex.filter { tabs.contains($0.label) }
            .sorted { $0.frame.minY < $1.frame.minY }.map { $0.label }
    }

    private func picked() -> [String] { tabs.filter { row($0).exists && row($0).isSelected } }

    private func waitFor(_ expected: [String], _ read: () -> [String]) -> Bool {
        let deadline = Date.now.addingTimeInterval(5)
        while Date.now < deadline {
            if read() == expected { return true }
            RunLoop.current.run(until: .now.addingTimeInterval(0.2))
        }
        return false
    }

    private func click(_ title: String, _ modifiers: XCUIElement.KeyModifierFlags = []) {
        let tab = row(title)
        XCUIElement.perform(withKeyModifiers: modifiers) { MainActor.assumeIsolated { tab.click() } }
    }

    /// Picks from a context menu's submenu. The menu bar's Spaces menu holds the same names, so the search stays inside.
    private func choose(_ title: String, from submenu: String) {
        let menu = app.menuItems[submenu].firstMatch
        menu.click()
        let item = menu.menuItems[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(submenu) doesn't list \(title)")
        item.click()
    }

    private func launchOnTabA() {
        launch(fixture: "tab-drag", arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Work"), "The tab-drag fixture never seeded")
        XCTAssertTrue(row("Tab A").waitForExistence(timeout: 5))
        click("Tab A")
        XCTAssertTrue(waitFor(["Tab A"], picked), "Tab A didn't open: \(picked())")
    }

    func testCommandAndShiftPickTabs() {
        launchOnTabA()
        click("Tab C", .command)
        XCTAssertTrue(waitFor(["Tab A", "Tab C"], picked), "⌘-click C: \(picked())")
        let screenshot = XCTAttachment(screenshot: sidebar.screenshot())
        screenshot.name = "tab-selection"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        Thread.sleep(forTimeInterval: 1)
        click("Tab C", .command)
        XCTAssertTrue(waitFor(["Tab A"], picked), "⌘-click C again: \(picked())")

        click("Tab A")
        Thread.sleep(forTimeInterval: 1)
        click("Tab D", .shift)
        XCTAssertTrue(waitFor(tabs, picked), "⇧-click D: \(picked())")
        click("Tab B", .shift)
        XCTAssertTrue(waitFor(["Tab A", "Tab B"], picked), "⇧-click B: \(picked())")

        // A plain click on a picked tab opens it alone.
        Thread.sleep(forTimeInterval: 1)
        click("Tab B")
        XCTAssertTrue(waitFor(["Tab B"], picked), "Click B: \(picked())")
    }

    func testPickedTabsCloseTogetherAndComeBackWithOneUndo() {
        launchOnTabA()
        click("Tab C", .shift)
        XCTAssertTrue(waitFor(["Tab A", "Tab B", "Tab C"], picked))
        row("Tab B").rightClick()
        app.menuItems["Archive 3 Tabs"].firstMatch.click()
        XCTAssertTrue(waitFor(["Tab D"], today), "Archive 3 Tabs: \(today())")
        XCTAssertTrue(waitFor(["Tab D"], picked), "The tab left isn't open: \(picked())")
        element("screen.toast").buttons["Undo"].click()
        XCTAssertTrue(waitFor(tabs, today), "One Undo: \(today())")
    }

    func testPickedTabsDragTogether() {
        launchOnTabA()
        click("Tab C", .command)
        XCTAssertTrue(waitFor(["Tab A", "Tab C"], picked))
        let from = row("Tab A").coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        let to = row("Tab D").coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8))
        from.click(forDuration: 0.3, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertTrue(waitFor(["Tab B", "Tab D", "Tab A", "Tab C"], today), "A and C past D: \(today())")
        XCTAssertEqual(picked(), ["Tab A", "Tab C"])
    }

    /// The open tab's page can't stay in a window whose sidebar no longer lists it.
    func testMovingTheOpenTabToAnotherSpaceTakesTheWindowAlong() {
        launch(fixture: "standard")
        XCTAssertTrue(waitForSpace("Work"), "The standard fixture never seeded")
        let tab = row("Today Tab")
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.click()
        tab.rightClick()
        choose("Personal", from: "Move to Space")
        XCTAssertTrue(waitForSpace("Personal"), "The window stayed on Work")
        XCTAssertTrue(row("Today Tab").waitForExistence(timeout: 5), "The tab isn't in Personal")
        XCTAssertTrue(row("Today Tab").isSelected, "The moved tab isn't the open one")
    }

    /// Another profile has its own session, so the tabs open again there: in order, open, and gone from here.
    func testMovingTabsAndFoldersToAnotherProfile() {
        launch(fixture: "two-profiles")
        XCTAssertTrue(waitForSpace("Work"), "The fixture never seeded")
        XCTAssertTrue(row("Tab C").waitForExistence(timeout: 5))
        row("Tab C").click()
        click("Tab D", .command)
        row("Tab C").rightClick()
        choose("Home", from: "Move to Space")
        XCTAssertTrue(waitForSpace("Home"), "The window stayed on Work")
        XCTAssertTrue(row("Tab D").waitForExistence(timeout: 5), "The tabs aren't in Home")
        XCTAssertEqual(today(), ["Tab C", "Tab D"])

        app.typeKey("1", modifierFlags: .control)
        XCTAssertTrue(waitForSpace("Work"))
        XCTAssertEqual(today(), ["Tab A", "Tab B"], "Only the folder's tabs stay in Work")
        row("Reading List").rightClick()
        choose("Home", from: "Move to")
        XCTAssertTrue(waitForSpace("Home"), "The window didn't follow the open tab in the folder")
        XCTAssertTrue(row("Reading List").waitForExistence(timeout: 5), "The folder isn't in Home")
        XCTAssertEqual(today(), tabs, "The folder came without its tabs")
        app.typeKey("1", modifierFlags: .control)
        XCTAssertTrue(waitForSpace("Work"))
        XCTAssertTrue(row("Reading List").waitForNonExistence(timeout: 5), "The folder is still in Work")
        XCTAssertEqual(today(), [], "Its tabs are still in Work")
    }

    /// The Archive couldn't be written (#338): a tab closed in the background stays listed, and the toast says why.
    func testTabStaysListedWhenArchivingFails() {
        launch(fixture: "archive-fails", arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Work"), "The fixture never seeded")
        XCTAssertTrue(row("Tab B").waitForExistence(timeout: 5))
        click("Tab B")
        XCTAssertTrue(waitFor(["Tab B"], picked))
        click("Tab A")
        XCTAssertTrue(waitFor(["Tab A"], picked))

        row("Tab B").rightClick()
        app.menuItems["Archive Tab"].firstMatch.click()
        XCTAssertTrue(element("screen.toast").staticTexts["Couldn't archive this tab. Try again."].waitForExistence(timeout: 5),
                      "Nothing says the tab wasn't archived")
        XCTAssertFalse(row("Tab B").waitForNonExistence(timeout: 3), "The tab left the sidebar without being archived")
        XCTAssertEqual(today(), ["Tab A", "Tab B"])
    }
}
