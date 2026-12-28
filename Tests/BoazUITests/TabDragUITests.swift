import XCTest

/// A tab picked up in the sidebar's list lifts, leaves a gap its own size, and the rows it passes slide into the room
/// it left, so the gap shows where it lands. Every drag holds the pointer still before letting go, and what the window
/// showed meanwhile is attached. The `tab-drag` fixture: Fav A; Reading List (Article One, Article Two), Docs and
/// Playground pinned; Tab A to Tab D in Today.
final class TabDragUITests: BoazUITestCase {
    private func row(_ title: String) -> XCUIElement { sidebar.buttons[title].firstMatch }

    /// Every button in the sidebar, read at once: a row's close button comes and goes with the pointer, and asking for
    /// them one after the other fails when one goes meanwhile.
    private func buttons() -> [(label: String, frame: CGRect)] {
        let sidebar = sidebar
        return MainActor.assumeIsolated {
            guard let all = try? sidebar.snapshot() else { return [] }
            var found: [(label: String, frame: CGRect)] = []
            var waiting: [any XCUIElementSnapshot] = [all]
            while let element = waiting.popLast() {
                if element.elementType == .button { found.append((element.label, element.frame)) }
                waiting += element.children
            }
            return found
        }
    }

    /// The titles of the rows under the space's header, top to bottom.
    private func rows() -> [String] {
        let top = spaceHeader.frame.maxY
        let known = ["Reading List", "Article One", "Article Two", "Docs", "Playground", "Fav A", "Tab A", "Tab B", "Tab C", "Tab D"]
        let seen = buttons()
        let found = seen.filter { known.contains($0.0) && $0.1.minY >= top }.sorted { $0.1.minY < $1.1.minY }.map { $0.0 }
        if found.isEmpty {
            let shown = seen.filter { known.contains($0.0) }.map { "\($0.0) \($0.1)" }.joined(separator: "; ")
            explain("header", spaceHeader)
            XCTFail("NO ROWS: header ends at \(top), now \(spaceHeader.frame), \(seen.count) buttons, rows: \(shown)")
        }
        return found
    }

    private func today() -> [String] { rows().filter { $0.hasPrefix("Tab ") } }

    private func waitFor(_ expected: [String], _ read: () -> [String], timeout: TimeInterval = 5) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if read() == expected { return true }
            RunLoop.current.run(until: .now.addingTimeInterval(0.2))
        }
        return false
    }

    private func point(_ element: XCUIElement, down: CGFloat = 0.5) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: down))
    }

    /// Drags a row slowly to `target`, holds it there, then lets go. The window as it looked on the way and while held
    /// is attached, frame by frame.
    private func drag(_ title: String, to target: XCUICoordinate, name: String) {
        var frames: [XCUIScreenshot] = []
        let camera = Timer(timeInterval: 0.25, repeats: true) { [mainWindow] _ in
            MainActor.assumeIsolated { frames.append(mainWindow.screenshot()) }
        }
        RunLoop.main.add(camera, forMode: .common)
        point(row(title)).click(forDuration: 0.3, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 1.5)
        camera.invalidate()
        XCTAssertFalse(frames.isEmpty, "\(name): nothing was captured while the tab was held")
        for (index, frame) in frames.enumerated() {
            let attachment = XCTAttachment(screenshot: frame)
            attachment.name = String(format: "%@-%02d", name, index)
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func launchOnTabs() {
        launch(fixture: "tab-drag")
        XCTAssertTrue(waitForSpace("Work"), "The tab-drag fixture never seeded")
        XCTAssertTrue(row("Tab A").waitForExistence(timeout: 5))
        XCTAssertEqual(today(), ["Tab A", "Tab B", "Tab C", "Tab D"])
    }

    func testTheGapShowsWhereATabLands() {
        launchOnTabs()

        // A middle tab down past the last one, then the last one up past the first.
        drag("Tab B", to: point(row("Tab D"), down: 0.8), name: "down")
        XCTAssertTrue(waitFor(["Tab A", "Tab C", "Tab D", "Tab B"], today), "B past D: \(today())")
        drag("Tab B", to: point(row("Tab A"), down: 0.2), name: "up")
        XCTAssertTrue(waitFor(["Tab B", "Tab A", "Tab C", "Tab D"], today), "B past A: \(today())")

        // Short of the neighbor's middle, and over nothing: back where it was.
        let before = rows()
        drag("Tab A", to: point(row("Tab C"), down: 0.2), name: "short")
        XCTAssertTrue(waitFor(before, rows), "A short of C's middle: \(rows())")
        drag("Tab A", to: point(element("sidebar.libraryButton")), name: "nowhere")
        XCTAssertTrue(waitFor(before, rows), "A over the bottom bar: \(rows())")

        // A click still opens a tab.
        point(row("Tab C")).click()
        XCTAssertTrue(mainWindow.webViews.staticTexts["Tab C"].waitForExistence(timeout: 10), "Clicking a tab didn't open it")
        XCTAssertEqual(rows(), before)
    }

    func testBetweenPinnedFoldersGroupsAndFavorites() {
        launchOnTabs()
        XCTAssertEqual(rows().prefix(5), ["Reading List", "Article One", "Article Two", "Docs", "Playground"])

        // Onto an open folder: first in it, where the gap is. Between two pinned tabs: there.
        drag("Tab A", to: point(row("Reading List"), down: 0.7), name: "folder")
        XCTAssertTrue(waitFor(["Reading List", "Tab A", "Article One", "Article Two", "Docs", "Playground", "Tab B", "Tab C", "Tab D"],
                              rows), "A onto Reading List: \(rows())")
        drag("Tab B", to: point(row("Playground"), down: 0.2), name: "pinned")
        XCTAssertTrue(waitFor(["Reading List", "Tab A", "Article One", "Article Two", "Docs", "Tab B", "Playground", "Tab C", "Tab D"],
                              rows), "B above Playground: \(rows())")

        // Out of Pinned, to the top of Today.
        drag("Docs", to: point(row("Tab C"), down: 0.2), name: "today")
        XCTAssertTrue(waitFor(["Reading List", "Tab A", "Article One", "Article Two", "Tab B", "Playground", "Docs", "Tab C", "Tab D"],
                              rows), "Docs above C: \(rows())")

        // Onto a closed group: in it.
        let target = row("Tab D").frame
        point(row("Tab D")).rightClick()
        if !app.menuItems["Add to New Group"].firstMatch.waitForExistence(timeout: 3) {
            // What did open, and whether the same click works a little later.
            func shown() -> String {
                let bar = Set(app.menuBars.menuItems.allElementsBoundByIndex.map { $0.title })
                return app.menuItems.allElementsBoundByIndex.map { $0.title }.filter { !bar.contains($0) }.joined(separator: ", ")
            }
            let first = shown()
            app.typeKey(.escape, modifierFlags: [])
            Thread.sleep(forTimeInterval: 2)
            let now = row("Tab D").frame
            point(row("Tab D")).rightClick()
            let later = app.menuItems["Add to New Group"].firstMatch.waitForExistence(timeout: 3)
            XCTFail("RIGHT CLICK at \(target) opened [\(first)]; 2 s later at \(now), found \(later), opened [\(shown())]; list \(rows())")
        }
        app.menuItems["Add to New Group"].firstMatch.click()
        XCTAssertTrue(element("screen.renameSheet").waitForExistence(timeout: 5))
        app.typeText("Later\r")
        let group = sidebar.buttons["sidebar.group.Later"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        point(group).click()
        XCTAssertTrue(waitForDisappearance(row("Tab D")), "Clicking the group didn't close it")
        drag("Tab C", to: point(group), name: "group")
        let joined = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'Later, group, 2 tabs'"), object: group)
        XCTAssertEqual(XCTWaiter().wait(for: [joined], timeout: 5), .completed, "C onto the group: \(group.label)")

        // Into Favorites.
        drag("Tab B", to: point(row("Fav A"), down: 0.5), name: "favorites")
        let top = spaceHeader.frame.minY
        let moved = Date.now.addingTimeInterval(5)
        while row("Tab B").frame.maxY > top, Date.now < moved { RunLoop.current.run(until: .now.addingTimeInterval(0.2)) }
        XCTAssertLessThanOrEqual(row("Tab B").frame.maxY, top, "B isn't in Favorites")
    }

    /// Past the sidebar's edge the held tab goes on as a system drag. Dropped where nothing takes it, it's back in its
    /// place, and the list still works.
    func testLeavingTheSidebarKeepsTheOrder() {
        launchOnTabs()
        let before = rows()
        drag("Tab B", to: mainWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)), name: "outside")
        XCTAssertTrue(waitFor(before, rows), "B out of the sidebar: \(rows())")
        drag("Tab B", to: point(row("Tab C"), down: 0.8), name: "after")
        XCTAssertTrue(waitFor(["Tab A", "Tab C", "Tab B", "Tab D"], today), "B past C: \(today())")
    }
}
