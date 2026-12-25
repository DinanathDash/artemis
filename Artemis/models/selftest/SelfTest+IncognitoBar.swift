// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// a new incognito window, like any window opening on an empty space, shows the
    /// bar ⌘T shows and its first pick opens there; ⌘L still grows out of the pill
    static func testIncognitoBar(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        let toolbar = defaults.object(forKey: BrowserToolbar.shownKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: BrowserToolbar.shownKey)
        defer {
            defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
            defaults.set(toolbar, forKey: BrowserToolbar.shownKey)
        }
        func barState(_ m: TabManager) -> String {
            "visible \(m.isCommandBarVisible) address \(m.commandBarEditsAddress) "
                + "origin \(String(describing: m.addressBarOrigin)) tabs \(m.currentSpace.tabs.count)"
        }
        func showsNewTabBar(_ m: TabManager) -> Bool {
            m.isCommandBarVisible && !m.commandBarEditsAddress && m.addressBarOrigin == nil
        }

        guard let incognito = await Scripting.openWindow(incognito: true),
            let window = BrowserWindows.shared.window(of: incognito)
        else { return record("incognito bar: a new incognito window opens", false) }
        await settle { incognito.isCommandBarVisible }
        record(
            "incognito bar: a new window opens on no page, straight to the ⌘T bar",
            showsNewTabBar(incognito) && incognito.currentSpace.tabs.isEmpty, barState(incognito))
        record(
            "incognito bar: a window with no page yet is announced to extensions",
            ExtensionManager.shared.privateWindow(of: incognito) != nil)

        // a url, so no engine suggestions go out
        let url = URL(string: "https://incognito-bar.selftest.example/")!
        becomeKey(window)
        await settle { window.firstResponder is NSTextView }
        // the window's first responder: a window that isn't key hands it the keyboard once it is
        let field = window.firstResponder as? NSTextView
        record(
            "incognito bar: the ⌘T bar's field has the window's keyboard", field != nil,
            "first responder \(window.firstResponder.map { "\(type(of: $0))" } ?? "none") key \(window.isKeyWindow)")
        if let field {
            field.insertText(url.absoluteString, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
            // typing folds the scope buttons away, which re-hosts the field
            try? await Task.sleep(for: .milliseconds(600))
            (window.firstResponder as? NSTextView)?.insertNewline(nil)
            await settle { !incognito.isCommandBarVisible }
            record("incognito bar: ↵ closes the bar", !incognito.isCommandBarVisible, barState(incognito))
        }
        await settle { incognito.selectedTab != nil }
        let page = incognito.selectedTab
        record(
            "incognito bar: a pick opens the window's first page there, privately",
            incognito.currentSpace.tabs.count == 1 && page?.isPrivate == true
                && page?.lastAttemptedURL?.host() == url.host()
                && !manager.spaces.contains { $0.tabs.contains { $0 === page } },
            "\(barState(incognito)) loaded \(page?.lastAttemptedURL?.absoluteString ?? "none")")

        incognito.urlFieldFocusRequest += 1
        await settle { incognito.isCommandBarVisible }
        record(
            "incognito bar: ⌘L on its page still grows the address bar out of the pill",
            incognito.isCommandBarVisible && !incognito.commandBarEditsAddress && incognito.addressBarOrigin != nil,
            barState(incognito))
        incognito.isCommandBarVisible = false
        await settle { incognito.addressBarOrigin == nil }
        window.close()

        let empty = Space(name: "SelfTest Empty", icon: "circle.fill")
        manager.spaces.append(empty)
        if let opened = await Scripting.openWindow(incognito: false, on: empty.id) {
            await settle { opened.isCommandBarVisible }
            record(
                "incognito bar: a new window onto an empty space opens the same ⌘T bar",
                showsNewTabBar(opened) && opened.selectedSpaceID == empty.id, barState(opened))
            let blank = URL(string: "about:blank")!
            opened.adoptIntoBrowser(blank, into: empty)
            record(
                "incognito bar: a page handed to that window shows, the bar closed over it",
                !opened.isCommandBarVisible && opened.selectedTab?.lastAttemptedURL == blank, barState(opened))
            let fresh = opened.newTab()
            await settle { opened.isCommandBarVisible }
            record(
                "incognito bar: a blank new tab opens the full ⌘T bar, not the address bar",
                showsNewTabBar(opened), barState(opened))
            let count = opened.currentSpace.tabs.count
            let pick = URL(string: "https://blank-tab.selftest.example/")!
            let engine = CommandBarEngine(manager: opened)
            if let first = engine.items(input: pick.absoluteString, scope: nil, textHits: [], suggestions: []).first {
                engine.run(first, input: pick.absoluteString, launch: engine.launch(for: [], address: false))
            }
            record(
                "incognito bar: its pick loads in that blank tab rather than beside it",
                opened.currentSpace.tabs.count == count && fresh.lastAttemptedURL?.host() == pick.host(),
                "tabs \(count) → \(opened.currentSpace.tabs.count), loaded \(fresh.lastAttemptedURL?.absoluteString ?? "none")")
            BrowserWindows.shared.window(of: opened)?.close()
        } else {
            record("incognito bar: a new window opens", false)
        }
        manager.deleteSpace(empty)

        // parent profile favourites are suggested and autofilled while typing in incognito, never on an empty bar
        let favURL = URL(string: "https://fav-incognito.selftest.example/home")!
        let favTab = BrowserTab(restoring: favURL, pinned: false)
        favTab.isEssential = true
        favTab.pinnedURL = favURL
        favTab.customName = "FavIncognito"
        manager.currentProfile.essentials.append(favTab)
        let privateManager = makeIncognito(from: manager)
        defer {
            manager.currentProfile.essentials.removeAll { $0.id == favTab.id }
            favTab.retire()
            privateManager.windowWillClose()
        }
        let privateBar = CommandBarEngine(manager: privateManager)
        record(
            "incognito bar: empty bar suggests no favourites",
            privateBar.items(input: "", scope: nil, textHits: [], suggestions: []).isEmpty)
        record(
            "incognito bar: typing a favourite's host prefix autofills it",
            privateBar.autofill(for: "fav-incognito")?.host == "fav-incognito.selftest.example",
            privateBar.autofill(for: "fav-incognito")?.host ?? "none")
        let favRows = privateBar.items(input: "favincognito", scope: nil, textHits: [], suggestions: [])
        let favHit = favRows.first {
            if case .favourite(_, let url) = $0.kind { return url == favURL }
            return false
        }
        record(
            "incognito bar: typing a favourite's name suggests it",
            favHit != nil && privateManager.switchableTabs.allSatisfy { $0.isPrivate },
            favRows.map(\.title).joined(separator: ", "))
        if let favHit {
            privateBar.run(favHit, input: "favincognito", launch: .normal)
            await settle { privateManager.selectedTab?.lastAttemptedURL == favURL }
        }
        let openedFav = privateManager.selectedTab
        record(
            "incognito bar: picking a favourite opens a private tab there, leaving the profile tab untouched",
            openedFav != nil && openedFav !== favTab && openedFav?.isPrivate == true
                && openedFav?.lastAttemptedURL == favURL && favTab.pendingURL == favURL,
            openedFav?.lastAttemptedURL?.absoluteString ?? "nil")
        let dedupedRows = privateBar.items(input: "favincognito", scope: nil, textHits: [], suggestions: [])
        let hasFavAfterOpen = dedupedRows.contains {
            if case .favourite = $0.kind { return true }
            return false
        }
        let hasOpenTabAfterOpen = dedupedRows.contains {
            if case .tab(let tab) = $0.kind { return tab === openedFav }
            return false
        }
        record(
            "incognito bar: once opened privately, the open tab replaces the duplicate favourite row",
            hasOpenTabAfterOpen && !hasFavAfterOpen,
            dedupedRows.map(\.id).joined(separator: ", "))
        privateManager.currentSpace.requiresUnlock = true
        record(
            "incognito bar: locked incognito hides favourite suggestions and autofill",
            privateBar.items(input: "favincognito", scope: nil, textHits: [], suggestions: [])
                .allSatisfy { if case .favourite = $0.kind { return false }; return true }
                && privateBar.autofill(for: "fav-incognito") == nil)

        if let main = mainWindow() { becomeKey(main) }
    }

    /// right-clicking a link offers Open Link in New Incognito Window after Open Link in New Tab and opens it privately
    static func testIncognitoLinkMenu(manager: TabManager) async {
        final class Hit: NSObject {
            @objc let absoluteLinkURL: URL
            init(_ url: URL) { absoluteLinkURL = url }
        }
        final class Element: NSObject {
            @objc let hitTestResult: Hit
            init(_ url: URL) { hitTestResult = Hit(url) }
        }
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }

        let base = URL(string: "https://selftest-linkmenu.example/")!
        let target = base.appendingPathComponent("secret")
        let tab = manager.newTab(select: true)
        defer {
            manager.hoveredLinkURL = nil
            manager.close(tab)
            if let main = mainWindow() { becomeKey(main) }
        }
        tab.webView.loadHTMLString("<a href='\(target)'>link</a>", baseURL: base)
        await settle { tab.url == base && !tab.isLoading }
        guard let view = tab.webView as? ArtemisWebView, let window = view.window,
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return record("incognito link menu: the page is up in a window", false) }

        let menuSelector = NSSelectorFromString("_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:")
        let protoHasSelector = objc_getProtocol("WKUIDelegatePrivate").map {
            protocol_getMethodDescription($0, menuSelector, false, true).name != nil
        } ?? false
        record(
            "incognito link menu: WebKit UI delegate declares the context-menu element SPI",
            protoHasSelector && tab.responds(to: menuSelector))

        func linkMenu() -> NSMenu {
            let menu = NSMenu()
            let openInNewWindow = NSMenuItem(title: "Open Link in New Window", action: nil, keyEquivalent: "")
            openInNewWindow.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindow")
            menu.addItem(openInNewWindow)
            return menu
        }

        let proposed = linkMenu()
        var forwarded: NSMenu?
        tab.webView(view, getContextMenuFromProposedMenu: proposed, forElement: Element(target), userInfo: nil) {
            forwarded = $0
        }
        let captured = view.contextMenuLink
        view.willOpenMenu(proposed, with: event)
        let openIndex = proposed.items.firstIndex { $0.title == "Open Link in New Tab" }
        let incognitoIndex = proposed.items.firstIndex { $0.title == "Open Link in New Incognito Window" }
        record(
            "incognito link menu: captures link from WebKit element and inserts item after Open Link in New Tab",
            forwarded === proposed && captured == target && view.contextMenuLink == nil
                && openIndex != nil && incognitoIndex == openIndex.map { $0 + 1 }
                && (incognitoIndex.flatMap { proposed.items[$0].representedObject as? URL }) == target,
            "titles \(proposed.items.map(\.title))")

        let plainMenu = NSMenu()
        plainMenu.addItem(withTitle: "Reload", action: nil, keyEquivalent: "")
        view.willOpenMenu(plainMenu, with: event)
        record(
            "incognito link menu: plain page menu omits the link item",
            !plainMenu.items.contains { $0.title == "Open Link in New Incognito Window" })

        let mailtoMenu = linkMenu()
        tab.webView(
            view, getContextMenuFromProposedMenu: mailtoMenu,
            forElement: Element(URL(string: "mailto:test@example.com")!), userInfo: nil) { _ in }
        view.willOpenMenu(mailtoMenu, with: event)
        record(
            "incognito link menu: non-web scheme omits the incognito item",
            !mailtoMenu.items.contains { $0.title == "Open Link in New Incognito Window" })

        manager.hoveredLinkURL = target
        let hoverMenu = linkMenu()
        view.willOpenMenu(hoverMenu, with: event)
        manager.hoveredLinkURL = nil
        record(
            "incognito link menu: falls back to hoveredLinkURL when element info is absent",
            hoverMenu.items.contains {
                $0.title == "Open Link in New Incognito Window" && ($0.representedObject as? URL) == target
            })

        let beforeManagers = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
        let beforeTabs = manager.spaces.flatMap(\.tabs).count
        if let incognitoIndex { proposed.performActionForItem(at: incognitoIndex) }
        await settle(.seconds(3)) {
            BrowserWindows.shared.allManagers.contains {
                $0.kind == .incognito && !beforeManagers.contains(ObjectIdentifier($0))
            }
        }
        let opened = BrowserWindows.shared.allManagers.first {
            $0.kind == .incognito && !beforeManagers.contains(ObjectIdentifier($0))
        }
        if let opened {
            await settle { opened.selectedTab != nil }
        }
        record(
            "incognito link menu: opens a private window on the link without touching the main browser",
            opened?.currentProfile.id == tab.profileID
                && opened?.currentSpace.tabs.count == 1
                && opened?.selectedTab?.isPrivate == true
                && opened?.selectedTab?.lastAttemptedURL == target
                && opened?.isCommandBarVisible == false
                && manager.spaces.flatMap(\.tabs).count == beforeTabs,
            "tabs \(opened?.currentSpace.tabs.count ?? -1) url \(String(describing: opened?.selectedTab?.lastAttemptedURL))")
        if let opened { BrowserWindows.shared.window(of: opened)?.close() }

        let afterManagers = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
        IncognitoWindow.open()
        await settle(.seconds(3)) {
            BrowserWindows.shared.allManagers.contains {
                $0.kind == .incognito && !afterManagers.contains(ObjectIdentifier($0))
            }
        }
        let blankIncognito = BrowserWindows.shared.allManagers.first {
            $0.kind == .incognito && !afterManagers.contains(ObjectIdentifier($0))
        }
        defer { if let blankIncognito { BrowserWindows.shared.window(of: blankIncognito)?.close() } }
        record(
            "incognito link menu: a subsequent plain New Incognito Window opens empty",
            blankIncognito != nil && blankIncognito?.currentSpace.tabs.isEmpty == true)
    }

    // MARK: - chrome.proxy compat layer
}
#endif
