// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// with two browser windows open, a Scout's links go to the one focused last
    static func testScoutHandOff(manager: TabManager) async {
        guard let first = BrowserWindows.shared.window(of: manager),
            let other = await Scripting.openWindow(incognito: false),
            let second = BrowserWindows.shared.window(of: other)
        else { return record("scout hand-off: two browser windows", false) }
        let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
        await settle { BrowserWindows.shared.manager(for: scoutWindow)?.selectedTab != nil }
        defer {
            scoutWindow.close()
            if second.isVisible { second.close() }
            becomeKey(first)
        }
        guard let scout = BrowserWindows.shared.manager(for: scoutWindow), let page = scout.selectedTab else {
            return record("scout hand-off: a Scout", false)
        }
        // the window whose manager made the tab; every window shares the spaces, so not where it lists
        func handed(_ index: Int) -> TabManager? {
            let link = URL(string: "https://handoff.selftest.example/\(index)")!
            scout.openLink(link, as: .backgroundTab, from: page)
            let tab = manager.allTabs.first { $0.lastAttemptedURL == link }
            defer { tab.map { manager.close($0) } }
            return tab?.maker
        }
        var landed: [Bool] = []
        for (index, (window, browser)) in [(first, manager), (second, other), (first, manager)].enumerated() {
            becomeKey(window)
            becomeKey(scoutWindow)
            landed.append(handed(index) === browser)
        }
        // the window focused last has closed: the one still open takes it
        becomeKey(second)
        becomeKey(scoutWindow)
        second.close()
        landed.append(handed(3) === manager)
        record(
            "scout hand-off: a Scout's ⌘-click goes to the browser window focused last, while it is open",
            landed.allSatisfy { $0 }, "\(landed)")
    }

    /// a Scout's popup and its links keep the profile of the page that opened them
    static func testScoutProfile(manager: TabManager) async {
        let home = manager.currentSpace
        let work = manager.createProfile(name: "SelfTest Scout Profile", icon: "person")
        let space = manager.createSpace(
            name: "Scout Profile", icon: "briefcase", appearance: home.appearance, profileID: work.id)
        manager.isCommandBarVisible = false
        manager.selectSpace(home)
        let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!, like: space)
        await settle { BrowserWindows.shared.manager(for: scoutWindow)?.selectedTab != nil }
        var popupWindow: NSWindow?
        var other: Space?
        defer {
            if popupWindow?.isVisible == true { popupWindow?.close() }
            if scoutWindow.isVisible { scoutWindow.close() }
            manager.isCommandBarVisible = false
            manager.selectSpace(home)
            other.map { manager.deleteSpace($0) }
            manager.deleteSpace(space)
            manager.deleteProfile(work)
        }
        guard let scout = BrowserWindows.shared.manager(for: scoutWindow), let page = scout.selectedTab,
            let view = page.onRequestNewTab?(page.webView.configuration, WKWindowFeatures())
        else { return record("scout profile: a Scout and its popup", false) }
        await settle { BrowserWindows.shared.allManagers.contains { $0.selectedTab?.webView === view } }
        let popup = BrowserWindows.shared.allManagers.first { $0.selectedTab?.webView === view }
        popupWindow = popup.flatMap { BrowserWindows.shared.window(of: $0) }
        let popupKept = popup?.currentSpace.profileID == work.id

        // the browser on the default profile: ⌘ and ⇧⌘ go to the page's profile, ⇧⌘ showing it
        @MainActor func opened(_ path: String, as route: LinkClick) -> BrowserTab? {
            let link = URL(string: "https://profile.selftest.example/\(path)")!
            scout.openLink(link, as: route, from: page)
            return manager.allTabs.first { $0.lastAttemptedURL == link }
        }
        @MainActor func lands(_ tab: BrowserTab?, in target: Space) -> Bool { target.tabs.contains { $0 === tab } }
        let behind = opened("behind", as: .backgroundTab)
        let front = opened("front", as: .foregroundTab)
        let shown = manager.selectedSpaceID == space.id && manager.selectedTabID == front?.id
        // the browser already on a space of that profile keeps the link there
        let current = manager.createSpace(
            name: "Scout Profile Current", icon: "folder", appearance: home.appearance, profileID: work.id)
        other = current
        manager.isCommandBarVisible = false
        let stays = opened("current", as: .backgroundTab)
        let kept = [lands(behind, in: space), lands(front, in: space), shown, lands(stays, in: current)]
        for tab in [behind, front, stays] { tab.map { manager.close($0) } }
        record(
            "scout profile: a Scout's popup and its ⌘ and ⇧⌘ clicks keep the profile of its page",
            popupKept && kept.allSatisfy { $0 },
            "popup \(popup == nil ? "none" : popupKept ? "kept" : "other"), ⌘ ⇧⌘ shown current \(kept)")
    }

    /// a browser-only command pressed in a Scout runs in the browser window and brings it forward
    static func testScoutCommands(manager: TabManager) async {
        guard let browserWindow = BrowserWindows.shared.window(of: manager) else {
            return record("scout commands: a browser window", false)
        }
        let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
        await settle { BrowserWindows.shared.manager(for: scoutWindow)?.selectedTab != nil }
        defer {
            manager.isLibraryOpen = false
            if scoutWindow.isVisible { scoutWindow.close() }
            becomeKey(browserWindow)
        }
        manager.isLibraryOpen = false
        becomeKey(scoutWindow)
        try? await Task.sleep(for: .milliseconds(300))
        press("y")
        await settle { manager.isLibraryOpen }
        let order = NSApp.orderedWindows
        let forward = (order.firstIndex(of: browserWindow) ?? .max) < (order.firstIndex(of: scoutWindow) ?? .max)
        record(
            "scout commands: ⌘Y in a Scout opens History in the browser window and brings that forward",
            manager.isLibraryOpen && forward, "library \(manager.isLibraryOpen) browser in front \(forward)")

        /// the menu bar's item whose title starts `prefix`, refreshed as opening its menu would
        func menuItem(_ prefix: String) -> NSMenuItem? {
            let menus = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu)
            for menu in menus {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
            }
            return menus.flatMap(\.items).first { $0.title.hasPrefix(prefix) }
        }

        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        manager.close(manager.newTab(url: URL(string: "about:blank"), select: false, in: manager.currentSpace))
        let closed = manager.closedTabs.count
        IncognitoWindow.open()
        var incognito: NSWindow?
        await settle {
            incognito = NSApp.windows.first { BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return incognito != nil
        }
        guard let incognito else { return record("scout commands: an incognito window opens", false) }
        becomeKey(incognito)
        var reopen: NSMenuItem?
        await settle {
            reopen = menuItem("Reopen Closed")
            return reopen?.isEnabled == false
        }
        // chosen as a person could: only while enabled
        if let reopen, reopen.isEnabled, let action = reopen.action { NSApp.sendAction(action, to: reopen.target, from: reopen) }
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "scout commands: Reopen Closed Tab in incognito leaves the browser window's closed tabs alone",
            reopen != nil && manager.closedTabs.count == closed && closed > 0,
            "closed \(closed) → \(manager.closedTabs.count), item \(reopen.map { $0.isEnabled ? "enabled" : "disabled" } ?? "missing")")
        incognito.close()

        let windows = BrowserWindows.shared.mainManagers
        Shortcuts.shared.set(nil, for: .newWindow)
        var unkeyed = false
        await settle {
            unkeyed = menuItem(ShortcutCommand.newWindow.title)?.keyEquivalent.isEmpty == true
            return unkeyed
        }
        IncognitoWindow.chooseNewWindowItem(.newWindow)
        await settle { BrowserWindows.shared.mainManagers.count > windows.count }
        let opened = BrowserWindows.shared.mainManagers.filter { made in !windows.contains { $0 === made } }
        Shortcuts.shared.reset(.newWindow)
        record(
            "scout commands: the menu's New Window opens a window from code with its key removed",
            unkeyed && opened.count == 1, "key removed \(unkeyed), opened \(opened.count)")
        for made in opened { BrowserWindows.shared.window(of: made)?.close() }
    }
}
#endif
