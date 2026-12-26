import AppKit
import XCTest

/// Site rules (PLAN-08): a link from another app to a ruled site opens in the rule's space, in the same window,
/// with no Quick Window; the toast's "Open in Personal" puts it back.
final class SpaceRoutingUITests: BoazUITestCase {
    private func openRoutedLink() {
        launch(fixture: "routing", arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Personal"), "The routing fixture never seeded")
        openFromAnotherApp([URL(string: "https://example.test/a")!])
    }

    /// What Mail does with a link: Launch Services hands it to this build of Boaz (by path, so it never reaches
    /// another installed Boaz or the default browser).
    private func openFromAnotherApp(_ urls: [URL]) {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()  // PlugIns
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()  // Products dir
        let appURL = ProcessInfo.processInfo.environment["BOAZ_UITEST_APP"].map(URL.init(fileURLWithPath:))
            ?? products.appendingPathComponent("Boaz.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: appURL.path), "No app at \(appURL.path)")
        let opened = expectation(description: "open")
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            XCTAssertNil(error)
            opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
    }

    /// The routed tab's sidebar row: the selected one, since the address field at the top shows the same host.
    private var routedTab: XCUIElement {
        sidebar.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", "example.test")).firstMatch
    }

    func testExternalOpenFollowsTheRule() {
        openRoutedLink()
        XCTAssertTrue(waitForSpace("Work"), "The ruled link didn't switch the window to Work")
        XCTAssertTrue(routedTab.waitForExistence(timeout: 10), "The routed tab isn't in Work")
        XCTAssertEqual(app.windows.count, 1, "A routed link must not open a second window")
        XCTAssertFalse(app.descendants(matching: .any)["screen.quickWindow"].exists, "A routed link opened a Quick Window")
        let toast = element("screen.toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "No toast after routing")
        XCTAssertTrue(toast.staticTexts["Opened in Work"].exists)
    }

    /// 150 links at once (#334): every one gets its tab in the sidebar. Its rows are lazy, so archiving them counts them.
    func testEveryTabOfABurstIsListed() {
        launch(fixture: "routing", arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Personal"), "The routing fixture never seeded")
        openFromAnotherApp((1...150).map { URL(string: "https://example.test/\($0)")! })
        XCTAssertTrue(waitForSpace("Work"), "The ruled links didn't switch the window to Work")
        XCTAssertTrue(routedTab.waitForExistence(timeout: 10), "The last tab isn't in Work")
        spaceHeader.rightClick()
        app.menuItems["Archive Today's Tabs"].firstMatch.click()
        XCTAssertTrue(element("screen.toast").staticTexts["Archived 150 tabs"].waitForExistence(timeout: 10),
                      "The sidebar didn't list all 150 tabs")
    }

    /// Chen: site rules are for links from other apps only. A tab typed into the command bar by hand stays in the
    /// space the window is showing, even for a ruled site.
    func testManualNewTabIgnoresTheRule() {
        launch(fixture: "routing", arguments: ["-BoazUITestToastSeconds", "30"])
        XCTAssertTrue(waitForSpace("Personal"), "The routing fixture never seeded")
        openCommandBar()
        let bar = element("screen.commandBar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "⌘T didn't open the command bar")
        let field = bar.textFields["control.commandBar.field"]
        field.typeText("https://example.test/b")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(bar))
        let tab = sidebar.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", "example.test")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "The new tab never opened")
        XCTAssertTrue(waitForSpace("Personal"), "A hand-typed new tab moved the window to the rule's space")
        XCTAssertFalse(element("screen.toast").staticTexts["Opened in Work"].waitForExistence(timeout: 3),
                       "A hand-typed new tab was routed by a site rule")
    }

    func testOpenInPreviousSpaceOverridesTheRule() {
        openRoutedLink()
        XCTAssertTrue(waitForSpace("Work"))
        let action = element("screen.toast").buttons["Open in Personal"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "The toast has no Open in Personal")
        action.click()
        XCTAssertTrue(waitForSpace("Personal"), "Open in Personal didn't switch back")
        XCTAssertTrue(routedTab.waitForExistence(timeout: 5), "The tab didn't move to Personal")
        XCTAssertEqual(app.windows.count, 1)
    }

    // MARK: Screens for the UI review (attached to the result bundle, CI only)

    /// Best effort: an element with no frame (a menu that already closed) is never asked for a screenshot.
    private func attach(_ element: XCUIElement, _ name: String) {
        guard element.exists, !element.frame.isEmpty else { return }
        let screenshot = XCTAttachment(screenshot: element.screenshot())
        screenshot.name = "routing-\(name)-\(appearance.rawValue)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Settings › Sites, Customize Space › Sites that open here and the tab menu's rule item, as screenshots.
    func testRuleScreens() {
        openRoutedLink()
        XCTAssertTrue(waitForSpace("Work"))
        let tab = routedTab
        XCTAssertTrue(tab.waitForExistence(timeout: 10))

        let stop = app.menuItems["Stop Opening example.test in Work"].firstMatch
        for _ in 0..<2 where !stop.exists {
            tab.rightClick()
            _ = stop.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(stop.exists, "The tab menu has no rule item")
        attach(app.menus.containing(NSPredicate(format: "title == %@", "Stop Opening example.test in Work")).firstMatch,
               "tab-menu")
        app.typeKey(.escape, modifierFlags: [])

        menu("View", "Customize Space…")
        let editor = element("screen.spaceEditor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        // A grouped Form's section header doesn't reliably surface as a staticText in the AX tree (on the
        // macOS 26 runner it isn't one), so match any element carrying the header as its label or title.
        let section = editor.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@",
                                  "Sites that open here", "Sites that open here"))
            .firstMatch
        let list = editor.scrollViews.firstMatch
        for _ in 0..<5 where !(section.exists && section.isHittable) { list.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(section.exists, "Customize Space has no Sites that open here")
        attach(editor, "customize-space")
        editor.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(waitForDisappearance(editor))

        let pane = openSettings(tab: "Sites")
        let rule = pane.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'example.test'")).firstMatch
        XCTAssertTrue(rule.waitForExistence(timeout: 5), "Settings › Sites lacks the rule")
        attach(app.windows.containing(.any, identifier: "screen.settings.sites").firstMatch, "settings-sites")
    }
}
