import XCTest

/// Today with more tabs than the sidebar shows. The tabs out of view are drawn light (`ItemRow.light`), and VoiceOver
/// still reaches every one, by the title and role it has in view.
final class LongSidebarUITests: BoazUITestCase {
    private nonisolated func title(_ number: Int) -> String { String(format: "Listed %03d", number) }

    /// The standard fixture's shape, with `count` tabs in Today and nothing else.
    @MainActor private func launchWithToday(_ count: Int, arguments: [String] = []) throws {
        let today = (1...count).map { number in
            ["id": "listed-\(number)", "title": title(number),
             "url": "data:text/html,<title>\(title(number))</title><h1>\(title(number))</h1>"]
        }
        let empty = [[String: Any]]()
        let space: [String: Any] = ["id": "space-work", "name": "Work", "icon": "\u{1F4BC}", "palette": "sky",
                                    "pinned": empty, "folders": empty, "today": today]
        let fixture: [String: Any] = ["spaces": [space], "favorites": empty, "archived": empty, "history": empty]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("long-sidebar-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: fixture).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        launch(generated: file, arguments: arguments)
        XCTAssertTrue(waitForSpace("Work"), "The long fixture never seeded")
    }

    /// The Today tabs in the accessibility tree, top to bottom.
    @MainActor private func listed() throws -> [(label: String, frame: CGRect)] {
        var found: [(label: String, frame: CGRect)] = []
        var waiting: [any XCUIElementSnapshot] = [try sidebar.snapshot()]
        while let element = waiting.popLast() {
            if element.elementType == .button, element.label.hasPrefix("Listed ") { found.append((element.label, element.frame)) }
            waiting += element.children
        }
        return found.sorted { $0.frame.minY < $1.frame.minY }
    }

    @MainActor private var list: XCUIElement {
        sidebar.scrollViews.allElementsBoundByIndex.max { $0.frame.height < $1.frame.height } ?? sidebar.scrollViews.firstMatch
    }

    @MainActor func testEveryTabIsListedAndNamedInViewOrNot() throws {
        try launchWithToday(150)
        XCTAssertTrue(sidebar.buttons[title(1)].firstMatch.waitForExistence(timeout: 10), "No Today tabs")
        let expected = (1...150).map { title($0) }

        let before = try listed()
        XCTAssertEqual(before.map(\.label).sorted(), expected, "Not every tab is listed by its title, once")
        let bottom = list.frame.maxY
        let below = before.filter { $0.frame.minY > bottom }
        XCTAssertGreaterThan(below.count, 100, "The list shows too much of itself to test what is out of view")
        XCTAssertTrue(before.allSatisfy { !$0.frame.isEmpty }, "A tab out of view has no place in the list")

        // The other end: the first tabs are out of view now, and the last one, light until now, opens on a click.
        let last = try XCTUnwrap(before.last).label
        let row = sidebar.buttons[last].firstMatch
        explain("last row", row)
        for _ in 0..<30 where !list.frame.contains(row.frame) { list.scroll(byDeltaX: 0, deltaY: -600) }
        let inView = list.frame.contains(row.frame)
        XCTAssertTrue(inView, "\(last) never scrolled into view")
        let after = try listed()
        XCTAssertEqual(after.map(\.label).sorted(), expected, "Scrolling changed which tabs are listed")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).click()
        let opened = mainWindow.webViews.firstMatch.waitForExistence(timeout: 10)
        if !opened { explain("last row after its click", row) }
        XCTAssertTrue(opened, "\(last) didn't open a page; row \(row.frame), list \(list.frame), selected \(row.isSelected)")
        XCTAssertTrue(row.isSelected, "\(last) isn't the open tab")
    }

    /// VoiceOver's "Today" rotor lands on a real row for every tab, and the last one, out of view, opens from there.
    @MainActor func testTheTodayRotorReachesTabsOutOfView() throws {
        try launchWithToday(150, arguments: ["-BoazUITestRotor", "Today"])
        let probe = sidebar.descendants(matching: .any)["sidebar.switchSpace"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 10))
        let tabs = try listed()
        let last = try XCTUnwrap(tabs.last).label
        let deadline = Date.now.addingTimeInterval(60)
        while (probe.value as? String ?? "").isEmpty, Date.now < deadline { RunLoop.current.run(until: .now + 0.5) }
        let found = probe.value as? String ?? ""
        XCTAssertTrue(found.hasPrefix("150 landed, last \(last), pressed true"), "The rotor: \(found)")
        let opened = sidebar.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", last)).firstMatch
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "\(last) didn't open from the rotor")
    }

    /// Enough tabs that some are light at the minimum window size, through the same checks as every screen.
    @MainActor func testLightRowsPassTheScreenChecks() throws {
        try launchWithToday(40, arguments: ["-BoazUITestWindowSize", "720x460"])
        XCTAssertTrue(sidebar.buttons[title(1)].firstMatch.waitForExistence(timeout: 10), "No Today tabs")
        let count = try listed().count
        XCTAssertEqual(count, 40)
        assertScreenIntact(element("screen.browser"), name: "browser-long-today")
    }

    /// The tab at the bottom of the list takes a right click as the others do, scrolled to the end or not.
    @MainActor func testTheLowestTabInViewHasItsMenu() throws {
        try launchWithToday(40, arguments: ["-BoazUITestWindowSize", "720x460"])
        XCTAssertTrue(sidebar.buttons[title(1)].firstMatch.waitForExistence(timeout: 10), "No Today tabs")
        for place in ["at the top", "a little down"] {
            let shown = list.frame
            let lowest = try XCTUnwrap(try listed().last { shown.contains($0.frame) }, "No tab in view \(place)")
            sidebar.buttons[lowest.label].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).rightClick()
            XCTAssertTrue(app.menuItems["New Tab Below"].firstMatch.waitForExistence(timeout: 5),
                          "No menu on \(lowest.label), the lowest tab in view \(place), at \(lowest.frame) in \(shown)")
            app.typeKey(.escape, modifierFlags: [])
            list.scroll(byDeltaX: 0, deltaY: -200)
        }
    }
}
