import XCTest

/// Favorites move as Team-board's tickets do: a tile picked up rides the pointer, the grid opens a slot where it would
/// land, and Pinned and Today take it at their top. The `favorites` fixture has four: Fav A, Fav B, Fav C, Fav D.
final class FavoritesDragUITests: BoazUITestCase {
    private func tile(_ title: String) -> XCUIElement { sidebar.buttons[title].firstMatch }

    /// The favorites' titles in grid order, read off their frames (rows first, then left to right).
    private func favoritesOrder() -> [String] {
        let top = spaceHeader.frame.minY
        return sidebar.buttons.allElementsBoundByIndex
            .filter { $0.label.hasPrefix("Fav ") && $0.frame.maxY <= top }
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
            .map { $0.label }
    }

    private func drag(_ element: XCUIElement, to target: XCUICoordinate) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.3, thenDragTo: target)
    }

    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func waitFor(_ order: [String], timeout: TimeInterval = 5) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if favoritesOrder() == order { return true }
            RunLoop.current.run(until: .now.addingTimeInterval(0.2))
        }
        return false
    }

    func testReorderAddAndRemoveByDragging() {
        launch(fixture: "favorites")
        XCTAssertTrue(waitForSpace("Work"), "The favorites fixture never seeded")
        XCTAssertTrue(tile("Fav A").waitForExistence(timeout: 5))
        XCTAssertEqual(favoritesOrder(), ["Fav A", "Fav B", "Fav C", "Fav D"])

        // Forward onto the next tile swaps the two.
        drag(tile("Fav A"), to: center(tile("Fav B")))
        XCTAssertTrue(waitFor(["Fav B", "Fav A", "Fav C", "Fav D"]), "A onto B: \(favoritesOrder())")

        // Back to the first cell from the last.
        drag(tile("Fav D"), to: center(tile("Fav B")))
        XCTAssertTrue(waitFor(["Fav D", "Fav B", "Fav A", "Fav C"]), "D onto B: \(favoritesOrder())")

        // To the last cell.
        drag(tile("Fav D"), to: center(tile("Fav C")))
        XCTAssertTrue(waitFor(["Fav B", "Fav A", "Fav C", "Fav D"]), "D onto C: \(favoritesOrder())")

        // A plain click still opens the favorite, and leaves the order alone.
        tile("Fav C").click()
        XCTAssertTrue(mainWindow.webViews.staticTexts["Fav C"].waitForExistence(timeout: 10), "Clicking a favorite didn't open it")
        XCTAssertEqual(favoritesOrder(), ["Fav B", "Fav A", "Fav C", "Fav D"])

        // Out to Today: it leaves Favorites and tops Today.
        drag(tile("Fav A"), to: center(sidebar.buttons["Today Tab"].firstMatch))
        XCTAssertTrue(waitFor(["Fav B", "Fav C", "Fav D"]), "A out to Today: \(favoritesOrder())")
        let row = sidebar.buttons["Fav A"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertLessThan(row.frame.minY, sidebar.buttons["Today Tab"].firstMatch.frame.minY, "Fav A isn't at the top of Today")

        // Out to Pinned: it tops Pinned.
        drag(tile("Fav D"), to: center(sidebar.buttons["Docs"].firstMatch))
        XCTAssertTrue(waitFor(["Fav B", "Fav C"]), "D out to Pinned: \(favoritesOrder())")
        let pinned = sidebar.buttons["Fav D"].firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        XCTAssertLessThan(pinned.frame.minY, sidebar.buttons["Docs"].firstMatch.frame.minY, "Fav D isn't at the top of Pinned")

        // A tab dragged in from the list is a system drag, which XCUITest's synthesized drags can't start, so it
        // isn't covered here.

        // Remove from Favorites in the tile's menu takes it off.
        tile("Fav B").rightClick()
        app.menuItems["Remove from Favorites"].firstMatch.click()
        XCTAssertTrue(waitFor(["Fav C"]), "Remove from Favorites: \(favoritesOrder())")
    }
}
