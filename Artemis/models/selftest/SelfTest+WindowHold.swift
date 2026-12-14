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
    /// a window that hasn't picked a tab on its space keeps its page when another window picks one
    static func testWindowHold(manager: TabManager) async {
        let space = manager.currentSpace
        let shown = manager.newTab(url: URL(string: "https://windowhold.selftest.example/shown")!, select: false)
        let picked = manager.newTab(url: URL(string: "https://windowhold.selftest.example/picked")!, select: false)
        manager.selectedTabID = shown.id
        let other = TabManager(kind: .main, startingOn: space.id)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BrowserWindows.shared.register(other, for: window)
        defer {
            window.close()
            manager.close(shown)
            manager.close(picked)
        }
        let before = other.selectedTab?.id
        manager.selectedTabID = picked.id
        record(
            "window hold: a new window keeps its page when another window on its space picks a tab",
            before == shown.id && other.selectedTab?.id == shown.id,
            "opened on shown \(before == shown.id), then on picked \(other.selectedTab?.id == picked.id)")

        let away = Space(name: "SelfTest Away", icon: "circle.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(away)
        manager.selectedTabID = shown.id
        let leaving = TabManager(kind: .main, startingOn: space.id)
        let closing = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        closing.isReleasedWhenClosed = false
        BrowserWindows.shared.register(leaving, for: closing)
        leaving.selectedTabID = picked.id
        leaving.selectSpace(away, animatePosition: false)
        closing.close()
        let saved = manager.sessionSnapshot()
        let savedSpace = saved.selectedSpaceID == space.id ? "own" : saved.selectedSpaceID == away.id ? "closed's" : "other"
        let savedTab = saved.spaces.first { $0.id == space.id }?.selectedTabID
        record(
            "window hold: the next launch opens on what the open window shows, not on a closed one's picks",
            saved.selectedSpaceID == space.id && savedTab == shown.id,
            "space \(savedSpace), page \(savedTab == shown.id ? "own" : savedTab == picked.id ? "closed's" : "other")")
        manager.spaces.removeAll { $0 === away }
        manager.selectSpace(space, animatePosition: false)
    }
}
#endif
