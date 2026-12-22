#if BOAZ_CHROMIUM
import AppKit
import SwiftUI

@MainActor
final class ChromiumApplicationMenu: NSObject, NSMenuItemValidation {
    private struct Entry {
        let command: BrowserCommand?
        let enabled: (BrowserState?) -> Bool
        let perform: (BrowserState?) -> Void
        let title: ((BrowserState?) -> String)?
        let checked: ((BrowserState?) -> Bool)?
        let hidden: (() -> Bool)?
    }
    private let activeBrowser: () -> BrowserState?
    /// The browser for window-independent commands (Manage Extensions…) while a pop-up is the key window.
    private let frontBrowser: () -> BrowserState?
    private let openScene: (String) -> Void
    private let quit: (Bool) -> Void
    private var entries: [Int: Entry] = [:]
    /// Items that hide with a setting ("Show AI features"); `refreshHidden` re-reads it.
    private var hideable: [NSMenuItem] = []

    init(activeBrowser: @escaping () -> BrowserState?, frontBrowser: @escaping () -> BrowserState?, openScene: @escaping (String) -> Void,
         quit: @escaping (Bool) -> Void) {
        self.activeBrowser = activeBrowser
        self.frontBrowser = frontBrowser
        self.openScene = openScene
        self.quit = quit
        super.init()
    }

    @objc private func handleQuit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        quit(Self.sessionIsEnding(event))
    }
    private static func sessionIsEnding(_ event: NSAppleEventDescriptor) -> Bool {
        let keyword = AEKeyword(kAEQuitReason)
        guard let reason = event.paramDescriptor(forKeyword: keyword) ?? event.attributeDescriptor(forKeyword: keyword) else {
            return false
        }
        switch reason.enumCodeValue {
        case OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAERestart), OSType(kAEShutDown), OSType(kAEQuitAll):
            return true
        default:
            return false
        }
    }

    func install() {
        entries.removeAll()
        hideable.removeAll()
        // Logout, restart and scripts send Quit as an Apple event; Chromium's own terminate path closes the windows
        // without requesting Boaz's shutdown, leaving the process running. Route it through Quit Boaz instead.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleQuit(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let result = NSMenu(title: title)
            item.submenu = result
            bar.addItem(item)
            return result
        }
        let app = menu("Boaz")
        // The panel shows the icon chosen in Settings (Sunset Drive, ...), not the bundle's Classic one.
        add(app, "About Boaz", enabled: { _ in true }) { _ in
            NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: MacAppIcon.image(MacAppIcon.selected)])
            NSApp.activate(ignoringOtherApps: true)
        }
#if SPARKLE
        // Touching Updates.shared here also starts the updater and its daily checks.
        if Updates.isConfigured {
            add(app, "Check for Updates…", enabled: { _ in Updates.shared.canCheck }) { _ in Updates.shared.check() }
        }
#endif
        add(app, "Settings…", enabled: { _ in true }, perform: { [weak self] _ in self?.openScene("settings") }, key: ",")
        add(app, "Manage Extensions…", enabled: { [weak self] _ in
            let browser = self?.frontBrowser()
            return browser?.isIncognito == false && browser?.manageChromiumExtensions != nil
        }) { [weak self] _ in self?.frontBrowser()?.manageChromiumExtensions?() }
        add(app, "Review Previous Extensions…", enabled: { [weak self] _ in
            let browser = self?.frontBrowser()
            return browser?.isIncognito == false && browser?.reviewPreviousChromiumExtensions != nil
        }) { [weak self] _ in self?.frontBrowser()?.reviewPreviousChromiumExtensions?() }
        app.addItem(.separator())
        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        app.addItem(servicesItem)
        NSApp.servicesMenu = services
        responder(app, "Hide Boaz", #selector(NSApplication.hide(_:)), key: "h")
        responder(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option])
        responder(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit Boaz", enabled: { _ in true }, perform: { [weak self] _ in self?.quit(false) }, key: "q")

        let hasEnginePage: (BrowserState?) -> Bool = {
            $0?.activeEnginePage?.state.lifecycle == .active
        }
        let hasChromiumPage: (BrowserState?) -> Bool = {
            $0?.activeEnginePage?.adapter is ChromiumEnginePageAdapter
        }
        let hasWebKitPage: (BrowserState?) -> Bool = {
            $0?.activeEnginePage?.kind == .webKit && $0?.activeEnginePage?.state.lifecycle == .active
        }
        let file = menu("File")
        add(file, "New Tab", command: .newTab) { $0?.commandMode = .newTab }
        for (title, scene, command) in [("New Window", "main", BrowserCommand.newWindow),
                ("New Incognito Window", "incognito", .newIncognitoWindow),
                ("New Quick Window", "little", .newLittleWindow)] {
            add(file, title, command: command, enabled: { _ in true }) { [weak self] _ in self?.openScene(scene) }
        }
        file.addItem(.separator())
        add(file, "Open Location…", command: .openLocation) {
            $0?.commandMode = $0?.activeTab == nil ? .newTab : .currentTab
        }
        add(file, "Close Tab", command: .closeTab, enabled: { browser in
            browser != nil || (NSApp.keyWindow?.styleMask.contains(.closable) == true && NSApp.keyWindow?.sheetParent == nil)
        }, title: { $0?.activeTab == nil ? "Close Window" : "Close Tab" }) {
            if let browser = $0 { browser.closeActive() } else { NSApp.keyWindow?.performClose(nil) }
        }
        add(file, "Reopen Closed Tab", command: .reopenClosedTab,
            enabled: { $0 != nil && $0?.isIncognito == false }) { $0?.reopenClosedTab() }

        file.addItem(.separator())
        add(file, "Print…", enabled: hasEnginePage, perform: { browser in
            if let page = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                do { try page.printPage() } catch { MacModel.shared.showToast(error.localizedDescription) }
            } else if hasWebKitPage(browser) { browser?.printActive() }
        }, key: "p")

        add(file, "Save Page as PDF…", enabled: hasEnginePage) { browser in
            if let page = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                ChromiumPageCapture.exportPDF(from: page, window: browser?.window) { MacModel.shared.showToast($0) }
            } else if hasWebKitPage(browser) { browser?.exportPDF() }
        }

        let edit = menu("Edit")
        responder(edit, "Undo", Selector(("undo:")), key: "z")
        responder(edit, "Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift])
        edit.addItem(.separator())
        responder(edit, "Cut", #selector(NSText.cut(_:)), key: "x")
        responder(edit, "Copy", #selector(NSText.copy(_:)), key: "c")
        responder(edit, "Paste", #selector(NSText.paste(_:)), key: "v")
        responder(edit, "Paste and Match Style", Selector(("pasteAndMatchStyle:")), key: "v",
                  modifiers: [.command, .option, .shift])
        responder(edit, "Select All", #selector(NSText.selectAll(_:)), key: "a")
        edit.addItem(.separator())
        add(edit, "Copy URL", command: .copyURL, enabled: { $0?.activeURL != nil }) { $0?.copyActiveURL() }

        add(edit, "Find…", command: .find, enabled: { $0?.activeTab != nil }) { $0?.findVisible = true }

        let passwords = menu("Passwords")
        add(passwords, "Fill Saved Password…", enabled: {
            ($0?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter)?.state.lifecycle == .active
        }) { browser in
            guard let browser, let page = browser.activeEnginePage?.adapter as? ChromiumEnginePageAdapter,
                  let window = browser.window, window.attachedSheet == nil else { return }
            Task { await ChromiumPasswordFill.run(on: page, window: window) { browser.model.showToast($0) } }
        }
        add(passwords, "Show All Passwords", enabled: { _ in true }, perform: { [weak self] _ in self?.openScene("passwords") })

        let view = menu("View")
        add(view, "Picture in Picture", command: .pictureInPicture, enabled: hasEnginePage) {
            $0?.togglePictureInPicture()
        }
        add(view, "Hide Sidebar", command: .toggleSidebar,
            title: { $0?.sidebarVisible == false ? "Show Sidebar" : "Hide Sidebar" }) { $0?.toggleSidebar() }
        add(view, "Reload Page", command: .reload, enabled: { $0?.activeTab != nil }) { $0?.reload() }
        add(view, "Reload Ignoring Cache", command: .hardReload, enabled: { $0?.activeTab != nil }) { $0?.hardReload() }
        add(view, "Back", command: .goBack, enabled: { $0?.activeTab != nil }) { $0?.goBack() }
        add(view, "Forward", command: .goForward, enabled: { $0?.activeTab != nil }) { $0?.goForward() }
        add(view, "Zoom In", enabled: { $0?.activeTab != nil }, perform: { $0?.zoom(.in) }, key: "+")
        add(view, "Zoom Out", enabled: { $0?.activeTab != nil }, perform: { $0?.zoom(.out) }, key: "-")
        add(view, "Actual Size", enabled: { $0?.activeTab != nil }, perform: { $0?.zoom(.reset) }, key: "0")
        add(view, "Ask Boaz", command: .askBoaz, enabled: { $0.map(AskChatPanel.isAvailable) == true },
            hidden: { !AskChatPanel.isOffered }, title: { $0?.askPanelVisible == true ? "Hide Ask Boaz" : "Ask Boaz" }) { $0?.toggleAskPanel() }
        add(view, "Summarize Page", enabled: { $0?.activeTab != nil }, hidden: { !AskChatPanel.isOffered },
            perform: { $0?.openPageAI(.summary) }, key: "s", modifiers: [.command, .option])
        add(view, "Ask This Page…", enabled: { $0?.activeTab != nil }, hidden: { !AskChatPanel.isOffered }) {
            $0?.openPageAI(.ask)
        }
        add(view, "Add Split View", command: .addSplitView, enabled: { $0?.activeTab != nil },
            title: { $0?.split == nil ? "Add Split View" : "Close Split View" }) { $0?.toggleSplit() }
        add(view, "Edit Site Style…", enabled: SiteStyleEditorPresenter.canEdit) { SiteStyleEditorPresenter.present(in: $0) }
        responder(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control])
        add(view, "Archive", command: .showArchive, enabled: { _ in true }) { [weak self] _ in self?.openScene("archive") }
        add(view, "Downloads…", enabled: { $0?.chromiumProfileIdentity != nil }) { $0?.libraryPanelPresented = true }
        let history = menu("History")
        // Chromium's own history page, for the current space's profile.
        add(history, "Show All History", enabled: { $0 != nil }, perform: { $0?.openChromiumPage("history") }, key: "y")

        let tabs = menu("Tabs")
        add(tabs, "Pin Tab", command: .pinTab, enabled: { $0?.activeTab != nil && $0?.isIncognito == false },
            title: { browser in browser?.activeTab.map { MacModel.shared.isPinned($0) } == true ? "Unpin Tab" : "Pin Tab" }) { $0?.togglePinActive() }
        add(tabs, "Next Tab", command: .nextTab) { $0?.cycleTab(by: 1) }
        add(tabs, "Previous Tab", command: .previousTab) { $0?.cycleTab(by: -1) }
        tabs.addItem(.separator())
        add(tabs, "Add Tab to New Group", command: .addTabToNewGroup, enabled: { $0?.canGroupActiveTab == true }) {
            $0?.addActiveTabToNewGroup()
        }
        add(tabs, "Collapse Group", enabled: { $0?.activeGroup != nil },
            title: { $0?.activeGroup?.isExpanded == false ? "Expand Group" : "Collapse Group" }) { $0?.toggleActiveGroup() }
        tabs.addItem(.separator())
        for number in 1...9 {
            add(tabs, "Favorite \(number)", enabled: { browser in
                guard let browser else { return false }
                return number <= MacModel.shared.favorites(profileID: browser.currentSpace?.profileID).count
            }, perform: { $0?.selectFavorite(number) }, key: String(number))
        }
        let spaces = menu("Spaces")
        add(spaces, "Next Space", command: .nextSpace) { $0?.shiftSpace(by: 1) }
        add(spaces, "Previous Space", command: .previousSpace) { $0?.shiftSpace(by: -1) }
        for number in 1...9 {
            add(spaces, "Space \(number)", enabled: { $0 != nil && MacModel.shared.sidebar.spaces.count >= number },
                title: { _ in
                    let values = MacModel.shared.sidebar.spaces
                    guard values.count >= number else { return "Space \(number)" }
                    let space = values[number - 1]
                    return (space.icon.map { $0 + " " } ?? "") + space.title
                }, perform: { $0?.selectSpace(number) }, key: String(number), modifiers: .control)
        }
        add(spaces, "New Space", command: .newSpace) { $0?.newSpace() }
        let pageMenu = menu("Page")
        add(pageMenu, "Site Permissions…", enabled: {
            guard let page = $0?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter else { return false }
            return page.state.lifecycle == .active && !page.state.isLoading
        }) { browser in
            guard let page = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter,
                  let window = browser?.window else { return }
            ChromiumSitePermissions.present(page: page, window: window)
        }

        let develop = menu("Develop")
        add(develop, "Responsive Viewport…", command: .responsiveDesignMode,
            enabled: hasEnginePage) { browser in
                if let page = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                    page.responsiveVisible = true
                } else if hasWebKitPage(browser) { browser?.toggleResponsiveDesign() }
            }
        let hasPage: (BrowserState?) -> Bool = {
            $0?.activeEnginePage?.adapter is ChromiumEnginePageAdapter
        }
        add(develop, "Show Developer Tools", enabled: hasPage, perform: {
            Self.showDevTools(BOAZ_DEVTOOLS_SHOW, browser: $0)
        }, key: "i", modifiers: [.command, .option])
        add(develop, "Show JavaScript Console", command: .javaScriptConsole, enabled: hasEnginePage) { browser in
            if hasWebKitPage(browser) { browser?.devTools.toggleConsole() }
            else { Self.showDevTools(BOAZ_DEVTOOLS_CONSOLE, browser: browser) }
        }
        add(develop, "Inspect Element", enabled: hasPage, perform: {
            Self.showDevTools(BOAZ_DEVTOOLS_INSPECT, browser: $0)
        }, key: "c", modifiers: [.command, .option])
        develop.addItem(.separator())
        add(develop, "Capture Visible Area…", enabled: hasEnginePage) { browser in
            if let adapter = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                ChromiumPageCapture.exportVisible(from: adapter, window: browser?.window) {
                    MacModel.shared.showToast($0)
                }
            } else if hasWebKitPage(browser) { browser?.captureScreenshot(fullPage: false) }
        }
        add(develop, "Capture Full Page…", enabled: hasEnginePage) { browser in
            if let adapter = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter {
                ChromiumPageCapture.exportFullPage(from: adapter, window: browser?.window) {
                    MacModel.shared.showToast($0)
                }
            } else if hasWebKitPage(browser) { browser?.captureScreenshot(fullPage: true) }
        }
        add(develop, "View Page Source", command: .viewSource, enabled: hasEnginePage) { browser in
            guard let browser else { return }
            if browser.activeEnginePage?.adapter is ChromiumEnginePageAdapter {
                ChromiumPageSource.show(in: browser)
            } else if hasWebKitPage(browser) { browser.viewPageSource() }
        }
        add(develop, "Show Storage…", enabled: hasEnginePage) { browser in
            if hasWebKitPage(browser) { browser?.showStorage() }
            else { Self.showDevTools(BOAZ_DEVTOOLS_STORAGE, browser: browser) }
        }
        add(develop, "Show Performance", enabled: hasChromiumPage) {
            Self.showDevTools(BOAZ_DEVTOOLS_PERFORMANCE, browser: $0)
        }
        add(develop, "Show Lighthouse", enabled: hasChromiumPage) {
            Self.showDevTools(BOAZ_DEVTOOLS_LIGHTHOUSE, browser: $0)
        }
        add(develop, "Empty Caches", command: .emptyCaches, enabled: { browser in
            hasEnginePage(browser) && !ChromiumCache.isPending(for: browser?.activeEnginePage?.profile)
        }) { browser in
            guard let browser else { return }
            if browser.activeEnginePage?.adapter is ChromiumEnginePageAdapter {
                ChromiumCache.clear(in: browser)
            } else if hasWebKitPage(browser) { browser.emptyCaches() }
        }
        develop.addItem(.separator())
        func state(_ browser: BrowserState?) -> DevTools.TabState {
            browser?.devTools[browser?.activeTabID] ?? DevTools.TabState()
        }
        add(develop, "Disable JavaScript", enabled: { $0?.activeEnginePage?.state.lifecycle == .active },
            checked: { state($0).javaScriptDisabled }) { $0?.toggleJavaScript() }
        develop.addItem(.separator())
        // Hidden diagnostic (docs/devtools.md): writes freezes to ~/Library/Logs/Boaz only. Off at every launch.
        add(develop, "Record Stalls and Hangs (Local File)", enabled: { _ in true },
            checked: { _ in StallRecorder.shared.isOn }) { browser in
            StallRecorder.shared.toggle { (browser?.activeTab?.url, nil) }
        }
        add(develop, "Mark Freeze Now (Samples All Processes)", enabled: { _ in StallRecorder.shared.isOn },
            perform: { _ in StallRecorder.shared.markNow() }, key: "f", modifiers: [.command, .option, .control])

        let window = menu("Window")
        responder(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        responder(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        responder(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window

        let help = menu("Help")
        add(help, "Report a Problem…", enabled: { _ in true }) { _ in MacModel.shared.reportProblem() }
        NSApp.helpMenu = help
        NSApp.mainMenu = bar
    }

    private static func showDevTools(_ action: BoazHostDevToolsAction, browser: BrowserState?) {
        guard let adapter = browser?.activeEnginePage?.adapter as? ChromiumEnginePageAdapter else { return }
        do { try adapter.showDevTools(action) }
        catch { MacModel.shared.showToast(error.localizedDescription) }
    }

    private func add(_ menu: NSMenu, _ title: String, command: BrowserCommand? = nil,
                     enabled: @escaping (BrowserState?) -> Bool = { $0 != nil },
                     hidden: (() -> Bool)? = nil,
                     title dynamicTitle: ((BrowserState?) -> String)? = nil,
                     checked: ((BrowserState?) -> Bool)? = nil,
                     perform: @escaping (BrowserState?) -> Void,
                     key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
        let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: key)
        item.target = self
        item.tag = entries.count + 1
        item.keyEquivalentModifierMask = modifiers
        entries[item.tag] = Entry(command: command, enabled: enabled, perform: perform, title: dynamicTitle,
                                  checked: checked, hidden: hidden)
        menu.addItem(item)
        if let hidden {
            item.isHidden = hidden()
            hideable.append(item)
        }
        _ = validateMenuItem(item)
    }
    private func responder(_ menu: NSMenu, _ title: String, _ selector: Selector,
                           key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let entry = entries[item.tag] else { return false }
        let browser = activeBrowser()
        if let title = entry.title { item.title = title(browser) }
        item.state = entry.checked?(browser) == true ? .on : .off
        if let command = entry.command {
            let shortcut = MacModel.shared.keyBindings.shortcut(command)
            item.keyEquivalent = shortcut.map { String($0.key.character) } ?? ""
            item.keyEquivalentModifierMask = shortcut?.modifierFlags ?? []
        }
        return entry.enabled(browser)
    }
    /// Re-reads each `hidden` after a setting change.
    func refreshHidden() {
        for item in hideable { item.isHidden = entries[item.tag]?.hidden?() == true }
    }
    @objc private func invoke(_ item: NSMenuItem) {
        guard validateMenuItem(item), let entry = entries[item.tag] else { return }
        entry.perform(activeBrowser())
    }
}

extension BrowserState {
    /// Opens one of Chromium's own pages (`chrome://<host>`) in this window, or goes to its tab when one is open.
    func openChromiumPage(_ host: String) {
        if let open = cycleTabs.first(where: { $0.url?.scheme == "chrome" && $0.url?.host() == host }) {
            activate(open)
        } else if let url = URL(string: "chrome://\(host)") {
            openTab(url, engine: .chromium)
        }
    }

    /// Summarize Page or Ask This Page for the active tab, as `PageAICommands` does in the WebKit app.
    func openPageAI(_ mode: PageAssistantView.Mode) {
        guard let tab = activeTab else { return }
        ai = .page(tabID: tab.id, mode: mode)
    }
}
#endif
