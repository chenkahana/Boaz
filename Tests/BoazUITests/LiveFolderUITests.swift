import XCTest

/// Live folders against canned github.com answers (`Fixtures/github-pulls.json`, read through `BOAZ_GITHUB_FIXTURE`).
/// `BOAZ_GITHUB_SIGNED_OUT` answers as if no one is signed in to github.com.
final class LiveFolderUITests: BoazUITestCase {
    private func launchSignedIn(signedIn: Bool = true, fixture library: String = "standard", answers: URL? = nil, arguments: [String] = []) {
        guard let fixture = answers ?? Bundle(for: Self.self).url(forResource: "github-pulls", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle(for: Self.self).url(forResource: "github-pulls", withExtension: "json") else {
            XCTFail("Missing Fixtures/github-pulls.json")
            return
        }
        var environment = ["BOAZ_GITHUB_FIXTURE": fixture.path]
        if !signedIn { environment["BOAZ_GITHUB_SIGNED_OUT"] = "1" }
        // Live folders are off per profile until turned on; the fixtures' own profile is "fixture-default".
        launch(fixture: library, environment: environment, arguments: ["-liveFoldersEnabled.fixture-default", "YES"] + arguments)
    }

    /// The space's menu (right-click its title in the sidebar, "Work" in the standard fixture) ▸ New Live Folder ▸
    /// GitHub Pull Requests. Scoped to the sidebar: an empty window also shows the space's name, big, in the content area.
    private func newPullRequestsFolder() {
        XCTAssertTrue(waitForSpace("Work"), "The Work space never appeared in the sidebar")
        spaceHeader.rightClick()
        app.menuItems["New Live Folder"].firstMatch.hover()
        app.menuItems["GitHub Pull Requests"].firstMatch.click()
    }

    private var folder: XCUIElement { mainWindow.descendants(matching: .any)["sidebar.folder.Pull Requests"].firstMatch }

    func testPullRequestsFolderListsPullRequestsWithBadges() {
        launchSignedIn()
        newPullRequestsFolder()
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "The Pull Requests folder never appeared")

        // Created by Me + Review Requests, with #116 (in both) listed once.
        let rows = ["Live folders for GitHub pull requests", "Docker: keep pnpm store between builds",
                    "Exclude testKit from the bundle", "Draft: try a new cache"]
        for title in rows {
            XCTAssertTrue(mainWindow.buttons[title].waitForExistence(timeout: 10), "\(title) isn't listed")
        }
        XCTAssertEqual(mainWindow.buttons.matching(NSPredicate(format: "label == %@", "Live folders for GitHub pull requests")).count, 1)
        XCTAssertFalse(mainWindow.buttons["chore(knip): drop unused exports"].exists, "Team Review Requests is off by default")

        let badges = mainWindow.descendants(matching: .any)
        XCTAssertTrue(badges["sidebar.livePull.checks.success"].firstMatch.exists)
        XCTAssertTrue(badges["sidebar.livePull.checks.failure"].firstMatch.exists)
        XCTAssertTrue(badges["sidebar.livePull.checks.pending"].firstMatch.exists)
        XCTAssertTrue(badges["sidebar.livePull.checks.none"].firstMatch.exists)
        assertScreenIntact(mainWindow, name: "live-folder")
    }

    func testFolderMenuTogglesAFilter() {
        launchSignedIn()
        newPullRequestsFolder()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))

        folder.rightClick()
        for item in ["Pull Requests", "Move to", "Copy All Links", "Change Icon…", "Rename…", "Delete Live Folder"] {
            XCTAssertTrue(app.menuItems[item].firstMatch.waitForExistence(timeout: 3), "\(item) is missing from the folder menu")
        }
        app.menuItems["Pull Requests"].firstMatch.hover()
        for item in ["Refresh", "Created by Me", "Review Requests", "Team Review Requests", "Assigned to Me", "Mentioned",
                     "Repositories", "Single Sign-On"] {
            XCTAssertTrue(app.menuItems[item].firstMatch.waitForExistence(timeout: 3), "\(item) is missing from Pull Requests")
        }
        // `mainWindow`'s own screenshot, not `app.screenshot()`: on macOS the latter captures the whole physical
        // display (every other window on the machine), not just this app.
        let screenshot = XCTAttachment(screenshot: mainWindow.screenshot())
        screenshot.name = "live-folder-menu"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        // Straight right into the submenu first, as a person would. A diagonal from "Pull Requests" to the filter
        // crosses "Move to", which closes the submenu, so the click lands on the window and toggles nothing.
        let pullRequests = app.menuItems["Pull Requests"].firstMatch
        pullRequests.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 30, dy: 0)).hover()
        app.menuItems["Team Review Requests"].firstMatch.click()
        XCTAssertTrue(mainWindow.buttons["chore(knip): drop unused exports"].waitForExistence(timeout: 10),
                      "Turning on Team Review Requests didn't list the team's pull request")
    }

    func testChangeIconOpensThePicker() {
        launchSignedIn()
        newPullRequestsFolder()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.rightClick()
        app.menuItems["Change Icon…"].firstMatch.click()
        let picker = app.descendants(matching: .any)["screen.iconPicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        assertScreenIntact(picker, name: "icon-picker")
    }

    /// Moved to another profile's space, the folder keeps its pull requests, each once.
    func testMovingTheFolderToAnotherProfileKeepsItsPullRequests() {
        launchSignedIn(fixture: "two-profiles", arguments: ["-liveFoldersEnabled.Other", "YES"])
        newPullRequestsFolder()
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "The Pull Requests folder never appeared")
        let title = "Docker: keep pnpm store between builds"
        XCTAssertTrue(mainWindow.buttons[title].waitForExistence(timeout: 10), "\(title) isn't listed")

        folder.rightClick()
        let move = app.menuItems["Move to"].firstMatch
        move.click()
        move.menuItems["Home"].firstMatch.click()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5), "The folder is still in Work")
        app.typeKey("2", modifierFlags: .control)
        XCTAssertTrue(waitForSpace("Home"))
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "The folder isn't in Home")
        XCTAssertTrue(mainWindow.buttons[title].waitForExistence(timeout: 10), "The folder came without its pull requests")
        XCTAssertEqual(mainWindow.buttons.matching(NSPredicate(format: "label == %@", title)).count, 1)
    }

    /// A pull request that closes before the move is gone from the folder in its new profile.
    func testAPullRequestClosedBeforeTheMoveLeaves() throws {
        let bundle = Bundle(for: Self.self)
        let source = try XCTUnwrap(bundle.url(forResource: "github-pulls", withExtension: "json", subdirectory: "Fixtures")
            ?? bundle.url(forResource: "github-pulls", withExtension: "json"))
        let answers = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try FileManager.default.copyItem(at: source, to: answers)
        defer { try? FileManager.default.removeItem(at: answers) }
        launchSignedIn(fixture: "two-profiles", answers: answers, arguments: ["-liveFoldersEnabled.Other", "YES"])
        newPullRequestsFolder()
        let open = "Docker: keep pnpm store between builds", closed = "Exclude testKit from the bundle"
        XCTAssertTrue(mainWindow.buttons[closed].waitForExistence(timeout: 10), "\(closed) isn't listed")

        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: answers)) as? [String: Any])
        let searches = try XCTUnwrap(root["searches"] as? [String: [[String: Any]]])
        root["searches"] = searches.mapValues { $0.filter { $0["title"] as? String != closed } }
        try JSONSerialization.data(withJSONObject: root).write(to: answers)

        folder.rightClick()
        let move = app.menuItems["Move to"].firstMatch
        move.click()
        move.menuItems["Home"].firstMatch.click()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5), "The folder is still in Work")
        app.typeKey("2", modifierFlags: .control)
        XCTAssertTrue(waitForSpace("Home"))
        XCTAssertTrue(mainWindow.buttons[open].waitForExistence(timeout: 10), "The folder came without its pull requests")
        XCTAssertTrue(mainWindow.buttons[closed].waitForNonExistence(timeout: 10), "The closed pull request is still listed")
    }

    func testSignedOutFolderAsksToSignIn() {
        launchSignedIn(signedIn: false)
        newPullRequestsFolder()
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "The Pull Requests folder never appeared")
        folder.rightClick()
        app.menuItems["Pull Requests"].firstMatch.hover()
        XCTAssertTrue(app.menuItems["Sign in to GitHub"].firstMatch.waitForExistence(timeout: 10),
                      "The folder's menu doesn't offer to sign in to GitHub")
    }

    func testAccountsSettingsListsProfiles() {
        launchSignedIn()
        let pane = openSettings(tab: "Accounts & Sync")
        XCTAssertTrue(pane.descendants(matching: .any)["control.liveFolders.profile"].firstMatch.waitForExistence(timeout: 5),
                      "Settings › Accounts & Sync lists no profiles to turn live folders on for")
        assertScreenIntact(pane, name: "settings-accounts")
    }
}
