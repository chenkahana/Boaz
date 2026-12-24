import AppKit
import BoazKit
import SwiftUI

/// Several tabs picked in the sidebar with ⌘ and ⇧, as files are in Finder (`TabSelection`).
extension BrowserState {
    /// The picked tabs in sidebar order, less any that no longer show (in a folder closed since, say); empty unless
    /// there are two or more.
    var selectedTabs: [SidebarItem] {
        guard tabSelection.ids.count > 1 else { return [] }
        let tabs = cycleTabs.filter { tabSelection.ids.contains($0.id) }
        return tabs.count > 1 ? tabs : []
    }

    /// The tabs an action on `tab` covers: every picked one when it's among them, else only itself.
    func selection(around tab: SidebarItem) -> [SidebarItem] {
        guard tabSelection.ids.contains(tab.id) else { return [tab] }
        let tabs = selectedTabs
        return tabs.contains { $0.id == tab.id } ? tabs : [tab]
    }

    /// A click on a tab in the sidebar: ⌘ adds or drops it, ⇧ picks everything up to it, ⌥ opens it beside the open
    /// tab. A plain one opens it and ends the selection.
    func click(_ tab: SidebarItem) {
        let flags = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.shift) {
            tabSelection.extend(to: tab.id, in: cycleTabs.map(\.id), open: activeTabID)
        } else if flags.contains(.command) {
            toggleSelected(tab)
        } else {
            tabSelection = TabSelection()
            if flags == .option { openInSplit(tab) } else { activate(tab) }
        }
    }

    func toggleSelected(_ tab: SidebarItem) {
        var selection = tabSelection
        // The open tab dropped from a selection hands the window to the nearest one left, so what's open is always in it.
        if tab.id == activeTabID {
            let tabs = cycleTabs
            guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
            let left = { (other: SidebarItem) in other.id != tab.id && selection.ids.contains(other.id) }
            guard let next = tabs[index...].first(where: left) ?? tabs[..<index].last(where: left) else { return }
            selection.toggle(tab.id, open: activeTabID)
            activate(next)
        } else {
            selection.toggle(tab.id, open: activeTabID)
        }
        tabSelection = selection
    }

    /// Closes every picked tab as its own Close would: Today's go to the Archive, pinned ones and favorites unload. One
    /// Undo brings the archived ones back.
    func closeSelectedTabs() {
        let tabs = selectedTabs
        tabSelection = TabSelection()
        closeTogether(tabs)
    }

    func copyURLs(of tabs: [SidebarItem]) {
        let links = tabs.compactMap { $0.url?.absoluteString }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        model.showToast(String(inflecting: "Copied ^[\(links.count) link](inflect: true)"))
    }

    /// A new group (in Today) or folder (in Pinned) with `tabs` in it, in order, ready to be named.
    func addToNewFolder(_ tabs: [SidebarItem], group: Bool) {
        guard let first = tabs.first else { return }
        withMotion(.standard) {
            guard let folder = group ? model.addToNewGroup(first) : model.addToNewFolder(first) else { return }
            model.move(Array(tabs.dropFirst()), into: folder.id)
            rename = .init(target: .item(folder), text: folder.title ?? "")
        }
    }
}

extension MacModel {
    /// Moves `tabs` to the end of `parentID`, in order.
    func move(_ tabs: [SidebarItem], into parentID: String) {
        for tab in tabs { move(tab.id, into: parentID, before: nil) }
    }

    /// Puts `tabs` in a row where `landed`, one of them, was just dropped.
    func gather(_ tabs: [SidebarItem], around landed: SidebarItem) {
        guard tabs.count > 1, let parent = item(landed.id)?.parentID else { return }
        let ids = Set(tabs.map(\.id))
        let below = sidebar.children(of: parent).drop { $0.id != landed.id }.first { !ids.contains($0.id) }
        for tab in tabs { move(tab.id, into: parent, before: below?.id) }
    }
}

/// The menu of a picked tab: what works on all of them at once.
struct TabSelectionMenu: View {
    @Environment(MacModel.self) private var model
    @Environment(BrowserState.self) private var browser
    let tabs: [SidebarItem]

    var body: some View {
        let isPrivate = browser.isIncognito
        let kinds = Set(tabs.map { model.container(of: $0)?.containerKind })
        if !isPrivate {
            if kinds == [.unpinned] || kinds == [.pinned] {
                let inToday = kinds == [.unpinned]
                Button(inToday ? "Add to New Group" : "Add to New Folder", systemImage: "folder.badge.plus") {
                    browser.addToNewFolder(tabs, group: inToday)
                }
                let folders = folders(inToday: inToday)
                if !folders.isEmpty {
                    Menu {
                        ForEach(folders) { folder in
                            Button(folder.title ?? (inToday ? Sidebar.newGroupTitle : "Folder")) {
                                withMotion(.standard) { model.move(tabs, into: folder.id) }
                            }
                        }
                    } label: { Label(inToday ? "Move to Group" : "Move to Folder", systemImage: "folder") }
                }
            }
            let otherSpaces = model.sidebar.spaces.filter { $0.id != browser.spaceID }
            if !kinds.contains(.favorites), !otherSpaces.isEmpty {
                Menu {
                    ForEach(otherSpaces) { space in
                        Button(space.title) { withMotion(.standard) { tabs.forEach { model.move($0, to: space) } } }
                    }
                } label: { Label("Move to Space", systemImage: "square.grid.2x2") }
            }
            Divider()
            let pinned = kinds == [.pinned]
            Button(pinned ? "Unpin \(tabs.count) Tabs" : "Pin \(tabs.count) Tabs", systemImage: pinned ? "pin.slash" : "pin") {
                withMotion(.standard) {
                    for tab in tabs where pinned || !model.isInPinned(tab) { browser.togglePin(tab) }
                }
            }
            if kinds != [.favorites] {
                Button("Add to Favorites", systemImage: "star") {
                    withMotion(.standard) { for tab in tabs where !model.isFavorite(tab) { model.addToFavorites(tab) } }
                }
            }
        }
        Button("Copy URLs", systemImage: "link") { browser.copyURLs(of: tabs) }
        Divider()
        let verb = isPrivate || kinds == [.unpinned] ? "Archive" : kinds.contains(.unpinned) ? "Close" : "Unload"
        Button("\(isPrivate ? "Close" : verb) \(tabs.count) Tabs", systemImage: verb == "Unload" ? "minus" : "xmark") {
            browser.closeSelectedTabs()
        }
    }

    /// Where the tabs could go: the space's groups or its pinned folders, less one that holds them all already.
    private func folders(inToday: Bool) -> [SidebarItem] {
        guard let space = browser.currentSpace else { return [] }
        let all = inToday ? model.groups(in: space)
            : model.pinnedItems(in: space).filter { $0.kind == .folder && $0.liveSource == nil }
        return all.filter { folder in !tabs.allSatisfy { $0.parentID == folder.id } }
    }
}
