import ApplicationServices
import CoreGraphics
import XCTest

/// Companion diagnostic, never a replacement for the stock XCUIElement click/rightClick tests.
final class HistoricalSidebarPointerProbe: BoazUITestCase {
    func testVisibleTodayTabReceivesPositionCheckedClick() throws {
        continueAfterFailure = false
        launch(environment: ["BOAZ_HIT_AUDIT": "1"])
        XCTAssertTrue(waitForSpace("Work"))
        let row = sidebar.buttons["Today Tab"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let point = try inspect(row, label: "today-before")
        point.click()
        XCTAssertTrue(mainWindow.webViews.staticTexts["Today Tab"].waitForExistence(timeout: 10),
                      "A real click at the visible row center did not load the fixture tab")
        XCTAssertTrue(row.isSelected, "A real click at the visible row center did not select the tab")
        snapshot("today-selected")
    }

    func testVisibleLiveFolderReceivesPositionCheckedRightClick() throws {
        continueAfterFailure = false
        let bundle = Bundle(for: Self.self)
        let fixture = try XCTUnwrap(bundle.url(forResource: "github-pulls", withExtension: "json", subdirectory: "Fixtures")
            ?? bundle.url(forResource: "github-pulls", withExtension: "json"))
        launch(environment: ["BOAZ_GITHUB_FIXTURE": fixture.path, "BOAZ_GITHUB_SIGNED_OUT": "1", "BOAZ_HIT_AUDIT": "1"],
               arguments: ["-liveFoldersEnabled.fixture-default", "YES"])
        XCTAssertTrue(waitForSpace("Work"))
        spaceHeader.rightClick()
        app.menuItems["New Live Folder"].firstMatch.hover()
        app.menuItems["GitHub Pull Requests"].firstMatch.click()
        let row = mainWindow.descendants(matching: .any)["sidebar.folder.Pull Requests"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let point = try inspect(row, label: "folder-before")
        point.rightClick()
        let menu = app.menuItems["Pull Requests"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Position-checked right click did not open the folder's actual menu")
        menu.hover()
        XCTAssertTrue(app.menuItems["Sign in to GitHub"].firstMatch.waitForExistence(timeout: 10),
                      "Folder context menu did not offer the signed-out action")
        // Menus live in separate native surfaces. This whole display belongs only to the disposable fixture host.
        let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        frame.name = "folder-real-context-menu"
        frame.lifetime = .keepAlways
        add(frame)
    }

    private func inspect(_ row: XCUIElement, label: String) throws -> XCUICoordinate {
        snapshot(label)
        let frame = row.frame
        let window = mainWindow.frame
        let scrollView = sidebar.scrollViews.firstMatch
        XCTAssertTrue(scrollView.exists, "Sidebar ScrollView missing")
        let viewport = scrollView.frame.intersection(window)
        let visible = viewport.intersection(frame)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let lines = ["row: \(row.identifier) \(row.label)", "row frame: \(frame)", "window: \(window)",
                     "scroll viewport: \(viewport)", "row/viewport intersection: \(visible)",
                     "row center: \(point)", "XCUI isHittable: \(row.isHittable)", owner(at: point)]
        let diagnostic = XCTAttachment(string: lines.joined(separator: "\n"))
        diagnostic.name = "\(label)-hit-owner"
        diagnostic.lifetime = .keepAlways
        add(diagnostic)
        print("Sidebar hit owner at \(label): \(lines.joined(separator: " | "))")
        XCTAssertFalse(frame.isEmpty)
        XCTAssertFalse(visible.isNull)
        XCTAssertTrue(visible.contains(point), "Refuse to click outside the visible row and scroll viewport")
        return mainWindow.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: point.x - window.minX, dy: point.y - window.minY))
    }

    private func owner(at p: CGPoint) -> String {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let owningWindow = windows.first { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"] else { return false }
            return CGRect(x: x, y: y, width: w, height: h).contains(p)
        }
        let cgOwner = "CG front regular window: \(owningWindow?[kCGWindowOwnerName as String] ?? "unknown") "
            + "pid=\(owningWindow?[kCGWindowOwnerPID as String] ?? "unknown") id=\(owningWindow?[kCGWindowNumber as String] ?? "unknown")"
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
        guard result == .success, let hit else {
            return "\(cgOwner) | AX point lookup unavailable: \(result.rawValue), trusted=\(AXIsProcessTrusted())"
        }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        func attr(_ key: String) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(hit, key as CFString, &value) == .success else { return "-" }
            return value as? String ?? "-"
        }
        return "\(cgOwner) | AX point owner pid=\(pid) role=\(attr(kAXRoleAttribute)) "
            + "title=\(attr(kAXTitleAttribute)) description=\(attr(kAXDescriptionAttribute)) identifier=\(attr(kAXIdentifierAttribute))"
    }

    private func snapshot(_ name: String) {
        let frame = XCTAttachment(screenshot: mainWindow.screenshot())
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }
}
