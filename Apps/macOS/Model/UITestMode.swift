import AppKit
import BoazKit

/// Launch contract for the BoazUITests suite. Inactive unless the app is launched with `-BoazUITest YES`, and only
/// in a test build: the ad hoc `.uitest` build (`make uitest`) or a development-channel Chromium build. A release
/// install launched with the flag stays a normal app.
enum UITestMode {
    static let isActive = UserDefaults.standard.bool(forKey: "BoazUITest") && isTestBuild

    /// The UI suite forces Low Power Mode for Ask (`BOAZ_UITEST_LOW_POWER=1`), like `forcesReduceMotion`.
    static var forcesLowPower: Bool {
        isActive && ProcessInfo.processInfo.environment["BOAZ_UITEST_LOW_POWER"] == "1"
    }

    /// How long the "slow" Ask fixture stays pending, in ms: `BOAZ_UITEST_ASK_DELAY`, 1500 by default. Only the UI suite
    /// sets it, so a test can observe a pending answer without racing it.
    static var askFixtureDelayMilliseconds: Int {
        guard isActive, let raw = ProcessInfo.processInfo.environment["BOAZ_UITEST_ASK_DELAY"], let ms = Int(raw), ms > 0 else {
            return 1500
        }
        return ms
    }

    /// The UI suite forces Reduce Motion for Ask (`BOAZ_UITEST_REDUCE_MOTION=1`): the system setting can't be set from a test.
    static var forcesReduceMotion: Bool {
        isActive && ProcessInfo.processInfo.environment["BOAZ_UITEST_REDUCE_MOTION"] == "1"
    }

    /// The canned Ask outcome the UI suite asks for (`BOAZ_UITEST_ASK`): "answered", "nothing", "failed" or "slow" (an
    /// answer after 1.5 s). Nil unless the test build is running under the UI suite.
    static var askFixture: String? {
        guard isActive else { return nil }
        return ProcessInfo.processInfo.environment["BOAZ_UITEST_ASK"].flatMap { $0.isEmpty ? nil : $0 }
    }

    private static var isTestBuild: Bool {
        Bundle.main.bundleIdentifier?.hasSuffix(".uitest") == true
            || Bundle.main.object(forInfoDictionaryKey: "BoazDistributionChannel") as? String == "development"
    }

    /// Wipes this bundle id's persisted defaults, not the `-BoazUITest YES` launch argument (a separate domain
    /// `removePersistentDomain` doesn't touch). Without this, a run inherits whatever the LAST run quit with —
    /// its window frame, which space/tab it had open (`MacModel.SavedWindow`, UserDefaults key "openWindows"),
    /// the chosen app icon — because this bundle id's UserDefaults persist across launches the same way the real
    /// app's would, while the on-disk store is a fresh temp directory every time. Call once, before anything
    /// reads a persisted default: `MacModel.shared` does, before the model exists, since the app creates it before
    /// `applicationDidFinishLaunching`.
    static func resetDefaultsIfNeeded() {
        // Only the ad hoc test build (`make uitest`), never a real install launched with the flag by mistake.
        guard isActive, let bundleID = Bundle.main.bundleIdentifier, bundleID.hasSuffix(".uitest") else { return }
        // A relaunch onto the same library stays the same Mac, or its Today tabs and groups would be another's.
        let deviceID = reusesStore ? UserDefaults.standard.string(forKey: Device.localIDKey) : nil
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        if let deviceID { UserDefaults.standard.set(deviceID, forKey: Device.localIDKey) }
        // Earlier runs' libraries, unless that run is still going.
        let temporary = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        where name.hasPrefix("BoazUITest-") {
            guard let pid = pid_t(name.dropFirst("BoazUITest-".count)), pid != getpid(),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name))
        }
    }

    /// `-BoazUITestAppearance light|dark` pins the app's appearance whatever the Mac is set to: `-AppleInterfaceStyle`
    /// can turn a Light Mac dark, but nothing in it turns a Dark Mac light.
    static func applyAppearanceIfNeeded() {
        guard isActive else { return }
        switch UserDefaults.standard.string(forKey: "BoazUITestAppearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }

    /// `-BoazUITestToastSeconds N` keeps toasts up for N seconds, so a test can audit one before it goes.
    static var toastSeconds: Double? {
        let seconds = UserDefaults.standard.double(forKey: "BoazUITestToastSeconds")
        return isActive && seconds > 0 ? seconds : nil
    }

    private static func path(_ key: String) -> URL? {
        guard isActive, let value = ProcessInfo.processInfo.environment[key], !value.isEmpty else { return nil }
        return URL(fileURLWithPath: value)
    }

    /// Fresh library directory for this run, so tests never touch the user's library. `BOAZ_UITEST_STORE_DIR` names
    /// one instead (a folder name in the app's own temporary directory, which the sandbox lets it write), that a
    /// relaunch in the same test reuses; the fixture seeds it only while it's empty.
    static let storeDirectory: URL? = isActive
        ? FileManager.default.temporaryDirectory.appendingPathComponent(
            storeName.map { "BoazUITestStore-\($0)" } ?? "BoazUITest-\(ProcessInfo.processInfo.processIdentifier)")
        : nil
    private static var storeName: String? {
        ProcessInfo.processInfo.environment["BOAZ_UITEST_STORE_DIR"].flatMap { $0.isEmpty || $0.contains("/") ? nil : $0 }
    }
    /// The test named the library directory, so this launch may be a relaunch onto an earlier run's library.
    static var reusesStore: Bool { isActive && storeName != nil }
    /// JSON describing spaces, pinned tabs and folders to seed (`BOAZ_UITEST_FIXTURES`).
    static var fixturesURL: URL? { path("BOAZ_UITEST_FIXTURES") }
    /// Downloads folder instead of ~/Downloads: `BOAZ_UITEST_DOWNLOADS_DIR`, else an empty one beside the run's
    /// library, so no test reads or writes the user's Downloads.
    static var downloadsDirectory: URL? {
        path("BOAZ_UITEST_DOWNLOADS_DIR") ?? storeDirectory?.appendingPathComponent("Downloads", isDirectory: true)
    }
    /// `-BoazUITestWindowSize 720x460` opens browser windows at that content size: dragging a window's corner
    /// doesn't resize it on the CI runner.
    static var windowSize: NSSize? {
        guard isActive, let parts = UserDefaults.standard.string(forKey: "BoazUITestWindowSize")?.split(separator: "x"),
              parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]) else { return nil }
        return NSSize(width: width, height: height)
    }
    /// Canned github.com answers for live folders (`BOAZ_GITHUB_FIXTURE`, in `GitHubWeb.Answer`'s format).
    static var githubFixtureURL: URL? { path("BOAZ_GITHUB_FIXTURE") }
}

/// The canned outcome for `UITestMode.askFixture`, so the bar's Ask glyph and result paths run without a model.
enum UITestAskFixture {
    static func outcome(_ name: String) async -> AskConversation.Outcome {
        switch name {
        case "nothing":
            return .nothing
        case "failed":
            return .failed("Canned failure for the UI suite.")
        case "slow":
            try? await Task.sleep(for: .milliseconds(UITestMode.askFixtureDelayMilliseconds))
            return .answered("Canned answer for the UI suite.")
        default:
            return .answered("Canned answer for the UI suite.")
        }
    }
}
