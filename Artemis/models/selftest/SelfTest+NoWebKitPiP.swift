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
    /// pages can't open WebKit's own Picture in Picture; the mini-player is the only one
    static func testNoWebKitPiP(manager: TabManager) async {
        let tab = manager.newTab(url: nil, select: false)
        await load(tab, html: "<html><body><video controls></video></body></html>")
        let js = "document.querySelector('video').webkitSupportsPresentationMode('picture-in-picture')"
        let supported = (try? await tab.webView.evaluateJavaScript(js)) as? Bool
        record("no webkit pip: a video can't enter WebKit's PiP", supported == false, "\(String(describing: supported))")

        // the page menu's item as WebKit hands it over with its own PiP off
        func menuItem(on tab: BrowserTab) async -> NSMenuItem? {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let item = menu.addItem(withTitle: "Enter Picture in Picture", action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierTogglePictureInPicture")
            item.isEnabled = false
            guard
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: tab.webView.window?.windowNumber ?? 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return nil }
            tab.webView.willOpenMenu(menu, with: event)
            await settle(.seconds(2)) { item.isEnabled }
            return item
        }
        let player = manager.miniPlayer
        // WebKit passes TogglePictureInPicture disabled on a menu with autoenablesItems = false
        // because `_allowsPictureInPictureMediaPlayback` is off; ArtemisWebView re-enables and
        // wires it to the mini-player once the top-level document has a video
        func makePiPMenu(on targetTab: BrowserTab) -> (NSMenu, NSMenuItem, NSEvent)? {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let pip = NSMenuItem(title: "Enter Picture in Picture", action: nil, keyEquivalent: "")
            pip.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierTogglePictureInPicture")
            pip.isEnabled = false
            menu.addItem(pip)
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: targetTab.webView.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)
            else { return nil }
            return (menu, pip, event)
        }

        if let (menu, pip, event) = makePiPMenu(on: tab) {
            tab.webView.willOpenMenu(menu, with: event)
            await settle(.seconds(2)) { pip.isEnabled }
            let enabled = pip.isEnabled && pip.target === tab.webView && pip.action != nil
            if let action = pip.action { NSApp.sendAction(action, to: pip.target, from: pip) }
            let entered = player.isActive && player.tab === tab
            var exitTitle = ""
            if let (menu2, pip2, event2) = makePiPMenu(on: tab) {
                tab.webView.willOpenMenu(menu2, with: event2)
                exitTitle = pip2.title
                if let action = pip2.action { NSApp.sendAction(action, to: pip2.target, from: pip2) }
            }
            let exited = !player.isActive
            record(
                "mini-player: context menu PiP item is enabled and toggles the mini-player",
                enabled && entered && exitTitle == "Exit Picture in Picture" && exited,
                "enabled=\(enabled) entered=\(entered) exitTitle=\(exitTitle) exited=\(exited)")
        } else {
            record("mini-player: context menu PiP item is enabled and toggles the mini-player", false, "no event")
        }

        let other = manager.newTab(url: nil, select: false)
        await load(other, html: "<html><body><video controls></video></body></html>")
        player.toggle(other)
        if let (menu, pip, event) = makePiPMenu(on: tab) {
            tab.webView.willOpenMenu(menu, with: event)
            await settle(.seconds(2)) { pip.isEnabled }
            if let action = pip.action { NSApp.sendAction(action, to: pip.target, from: pip) }
        }
        await settle { player.isActive && player.tab === tab }
        record(
            "mini-player: context menu PiP switches from another tab's mini-player",
            player.isActive && player.tab === tab && !other.isMiniPlayerActive,
            "active=\(player.isActive) same=\(player.tab === tab)")
        player.exitIfActive(for: tab)
        manager.close(other)

        let locking = makeIncognito(from: manager)
        if let lockedTab = locking.currentSpace.tabs.first {
            await load(lockedTab, html: "<html><body><video controls></video></body></html>")
            locking.currentSpace.requiresUnlock = true
            let unlocked = manager.spaces.filter { $0.requiresUnlock && !SpaceLock.shared.isLocked($0) }
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            if let (menu, pip, event) = makePiPMenu(on: lockedTab) {
                lockedTab.webView.willOpenMenu(menu, with: event)
                try? await Task.sleep(for: .milliseconds(100))
                record(
                    "mini-player: context menu PiP stays disabled behind a locked space",
                    SpaceLock.shared.isLocked(locking.currentSpace) && !pip.isEnabled,
                    "locked=\(SpaceLock.shared.isLocked(locking.currentSpace)) enabled=\(pip.isEnabled)")
            }
            for space in unlocked { SpaceLock.shared.requireUnlock(for: space) }
            locking.currentSpace.requiresUnlock = false
        }
        locking.windowWillClose()

        let framed = manager.newTab(url: nil, select: false)
        await load(framed, html: "<html><body><iframe srcdoc='<video controls></video>'></iframe></body></html>")
        record(
            "mini-player: the page menu doesn't offer it for a video in a frame, which it can't take",
            await menuItem(on: framed)?.isEnabled == false)
        manager.close(framed)

        // the panel holds the page's web view, so a page going away must take it down
        player.toggle(tab)
        let opened = player.isActive
        manager.close(tab)
        record(
            "mini-player: closing its tab closes the panel",
            opened && !player.isActive && !tab.isMiniPlayerActive, "opened=\(opened)")
        let moved = BrowserTab()
        player.toggle(moved)
        let reopened = player.isActive
        moved.rebuildWebView(with: WKWebsiteDataStore.nonPersistent())
        record(
            "mini-player: a tab rebuilt in another jar leaves it",
            reopened && !player.isActive, "opened=\(reopened)")
    }
}
#endif
