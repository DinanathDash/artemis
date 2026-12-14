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
    /// a tab moved onto a space this window has already used is what that space opens on
    static func testSpaceMovePick(manager: TabManager) async {
        let home = manager.currentSpace
        let away = manager.createSpace(
            name: "Move Pick", icon: "tray", appearance: home.appearance, profileID: home.profileID)
        defer {
            manager.isCommandBarVisible = false
            manager.selectSpace(home)
            manager.deleteSpace(away)
        }
        manager.isCommandBarVisible = false
        let before = manager.newTab(
            url: URL(string: "https://spacemove.selftest.example/before")!, select: true, opensBar: false)
        manager.selectSpace(home)
        let moved = manager.newTab(
            url: URL(string: "https://spacemove.selftest.example/moved")!, select: true, opensBar: false)
        manager.moveTab(moved, toSpace: away)
        manager.selectSpace(away)
        record(
            "space move: a tab moved to a space this window used is what it opens on",
            manager.currentSpace.id == away.id && manager.selectedTabID == moved.id,
            manager.selectedTabID == before.id ? "the earlier pick" : "another tab")

        let favourite = manager.newTab(
            url: URL(string: "https://spacemove.selftest.example/favourite")!, select: true, opensBar: false)
        manager.toggleEssential(favourite)
        manager.focus(favourite)
        defer { manager.removeEssential(favourite) }
        manager.selectSpace(home)
        let second = manager.newTab(
            url: URL(string: "https://spacemove.selftest.example/second")!, select: true, opensBar: false)
        manager.moveTab(second, toSpace: away)
        manager.selectSpace(away)
        record(
            "space move: a tab moved to a space showing a favourite is what it opens on",
            manager.activeEssentialID == nil && manager.selectedTabID == second.id,
            "favourite shown \(manager.activeEssentialID == favourite.id)")
    }

    /// moving the tab on screen to another space leaves the window on the tab shown before it
    static func testSpaceMoveBack(manager: TabManager) async {
        let home = manager.currentSpace
        let away = manager.createSpace(
            name: "Move Back", icon: "tray", appearance: home.appearance, profileID: home.profileID)
        manager.isCommandBarVisible = false
        manager.selectSpace(home)
        let tabs = (0..<4).map {
            manager.newTab(url: URL(string: "https://spaceback.selftest.example/\($0)")!, select: true, opensBar: false)
        }
        // a second window that has never been to this space
        let other = TabManager(kind: .main, startingOn: away.id)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BrowserWindows.shared.register(other, for: window)
        defer {
            window.close()
            tabs.forEach { manager.close($0) }
            manager.deleteSpace(away)
        }
        manager.selectedTabID = tabs[1].id
        manager.selectedTabID = tabs[2].id
        manager.moveTab(tabs[2], toSpace: away)
        record(
            "space move: moving the shown tab away lands on the tab shown before it",
            manager.currentSpace.id == home.id && manager.selectedTabID == tabs[1].id,
            "shows \(tabs.firstIndex { $0.id == manager.selectedTabID }.map { "tab \($0)" } ?? "another tab")")
        manager.selectedTabID = tabs[0].id
        record(
            "space move: a window that never visited the space still follows its picks after a move",
            other.selectedTab(in: home)?.id == tabs[0].id,
            "follows \(other.selectedTab(in: home)?.id == tabs[0].id), stuck \(other.selectedTab(in: home)?.id == tabs[1].id)")
        manager.close(tabs[0])
        manager.selectedTabID = tabs[3].id
        record(
            "space move: a window that never visited the space still follows its picks after a close there",
            other.selectedTab(in: home)?.id == tabs[3].id,
            "follows \(other.selectedTab(in: home)?.id == tabs[3].id), stuck \(other.selectedTab(in: home)?.id == tabs[1].id)")
    }
}
#endif
