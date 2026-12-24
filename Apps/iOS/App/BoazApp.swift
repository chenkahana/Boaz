import BackgroundTasks
import CloudKit
import CoreSpotlight
import BoazKit
import SwiftUI
import TipKit
import UIKit

@main
struct BoazApp: App {
    @UIApplicationDelegateAdaptor(BoazAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    private var model: AppModel { delegate.model }

    /// Background refresh that pulls other devices' changes.
    static let syncTaskID = "com.chenkahana.boaz.sync"

    init() {
        #if DEBUG
        // UI tests: a tip popover over the toolbar takes its controls away from XCUITest whenever TipKit decides to
        // show it, so tests run without tips.
        if UserDefaults.standard.bool(forKey: "BoazUITest") { Tips.hideAllTipsForTesting() }
        #endif
        // Gesture tips: each shows once, and at most one a day, so they stay out of the way.
        try? Tips.configure([.displayFrequency(.daily)])
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "BoazUITest"),
               UserDefaults.standard.bool(forKey: "BoazUITestStockWebKit"),
               let raw = UserDefaults.standard.string(forKey: "BoazUITestOpen"),
               let url = URL(string: raw), url.scheme == "http", url.host() == "127.0.0.1" {
                StockWebKitBackSwipeProbe(url: url)
            } else {
                browserRoot
            }
            #else
            browserRoot
            #endif
        }
        // With a hardware keyboard: the Mac's shortcuts for a new tab and the address.
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { model.beginSearch(.newTab) }.keyboardShortcut("t")
                Button("Open Location") { model.beginSearch(.currentTab) }.keyboardShortcut("l")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // On the way out the page is still drawn; once in the background it can't render a preview.
            if phase == .inactive { model.captureActiveSnapshot() }
            // The database lives in the App Group container: never hold a lock on it while suspended.
            if phase == .background {
                Self.scheduleSyncRefresh()
                model.suspendDatabase()
            } else {
                BoazStore.resumeDatabases()
            }
            #if AUTOFILL_EXTENSION
            // Passwords that arrived through iCloud Keychain, for the suggestions above the keyboard in other apps.
            if phase == .active { Task { await AutoFillIdentities.refresh() } }
            #endif
        }
        .backgroundTask(.appRefresh(Self.syncTaskID)) {
            await Self.scheduleSyncRefresh()
            await model.backgroundSync()
        }
    }

    private var browserRoot: some View {
        RootView()
            .environment(model)
            .task { await model.start() }
            // UI tests (`-BoazUITest YES -BoazUITestOpen <address>`): open an address once the app is up.
            .task {
                guard UserDefaults.standard.bool(forKey: "BoazUITest"),
                      let raw = UserDefaults.standard.string(forKey: "BoazUITestOpen"), let url = URL(string: raw) else { return }
                try? await Task.sleep(for: .seconds(2))
                DeepLink.handle(url, model: model)
            }
            .onOpenURL { url in DeepLink.handle(url, model: model) }
            // A page handed off from the Mac opens as a new tab on top (web addresses only, as `boaz://open`).
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                guard let url = activity.webpageURL else { return }
                DeepLink.handle(url, model: model)
            }
            // A pinned tab or favorite picked in Spotlight opens as a new tab.
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let url = model.sidebar.items.first(where: { $0.id == id })?.url else { return }
                DeepLink.handle(url, model: model)
            }
    }

    static func scheduleSyncRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: syncTaskID)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Owns the app model so iCloud change pushes can reach sync.
final class BoazAppDelegate: NSObject, UIApplicationDelegate {
    let model = AppModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else { return .noData }
        await model.backgroundSync()
        return .newData
    }
}
