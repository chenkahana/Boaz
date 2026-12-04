import BackgroundTasks
import CloudKit
import CoreSpotlight
import BoazKit
import SwiftUI
import WebKit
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
        // Gesture tips: each shows once, and at most one a day, so they stay out of the way.
        try? Tips.configure([.displayFrequency(.daily)])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { await model.start() }
                // SCRATCH (never merged): open a debug URL given as a launch argument.
                .task {
                    if let mode = UserDefaults.standard.string(forKey: "BoazDebugScroll") {
                        try? await Task.sleep(for: .seconds(25))
                        if let tab = model.activeTab {
                            let page = model.page(for: tab)
                            _ = try? await page.callJavaScript("window.scrollTo(0, 1500)")
                            if mode == "up" {
                                try? await Task.sleep(for: .seconds(6))
                                _ = try? await page.callJavaScript("window.scrollTo(0, 1200)")
                            }
                        }
                    }
                    if let raw = UserDefaults.standard.string(forKey: "BoazDebugWP"), let url = URL(string: raw) {
                        try? await Task.sleep(for: .seconds(6))
                        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                        if let win = scene?.keyWindow {
                            let host = UIHostingController(rootView: DebugWP(url: url, mods: UserDefaults.standard.bool(forKey: "BoazDebugMods")))
                            host.view.frame = win.bounds
                            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                            win.addSubview(host.view)
                            DebugWP.keep.append(host)
                        }
                    }
                    if let raw = UserDefaults.standard.string(forKey: "BoazDebugWK"), let url = URL(string: raw) {
                        try? await Task.sleep(for: .seconds(6))
                        let c = WKWebViewConfiguration()
                        if UserDefaults.standard.bool(forKey: "BoazDebugDesktop") { c.defaultWebpagePreferences.preferredContentMode = .desktop }
                        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                        if let win = scene?.keyWindow {
                            let wv = WKWebView(frame: win.bounds, configuration: c)
                            wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                            win.addSubview(wv)
                            wv.load(URLRequest(url: url))
                        }
                    }
                    if let raw = UserDefaults.standard.string(forKey: "BoazDebugOpen"), let url = URL(string: raw) {
                        try? await Task.sleep(for: .seconds(6))
                        DeepLink.handle(url, model: model)
                    }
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

/// SCRATCH (never merged): logs a debug probe's messages from the page.
final class DebugMessages: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        NSLog("BZDBG %@", String(describing: message.body))
    }
}

/// SCRATCH (never merged): a standalone WebPage in a plain view, to see whether the page loads outside Boaz's browser view.
struct DebugWP: View {
    nonisolated(unsafe) static var keep: [UIViewController] = []
    let url: URL
    let mods: Bool
    @State private var page = WebPage()
    var body: some View {
        Group {
            if mods {
                WebView(page).webViewBackForwardNavigationGestures(.enabled).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else {
                WebView(page)
            }
        }
        .background(Color.white)
        .task { _ = page.load(url) }
    }
}
