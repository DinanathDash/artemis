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
    /// an old tab unpinned or let out of its folder or split starts its archive clock in Today
    static func testArchiveClock(manager: TabManager) async {
        let profile = manager.currentProfile
        let hours = profile.archiveAfterHours
        profile.archiveAfterHours = 1
        let pin = manager.newTab(url: URL(string: "https://archiveclock.selftest.example/pin")!, select: false, opensBar: false)
        let filed = manager.newTab(url: URL(string: "https://archiveclock.selftest.example/filed")!, select: false, opensBar: false)
        let panes = (0..<2).map {
            manager.newTab(url: URL(string: "https://archiveclock.selftest.example/pane\($0)")!, select: false, opensBar: false)
        }
        let previous = manager.selectedTabID
        defer {
            profile.archiveAfterHours = hours
            ([pin, filed] + panes).forEach { manager.close($0) }
            manager.selectedTabID = previous
        }
        let split = manager.createSplit(panes, anchor: panes[0])
        manager.selectedTabID = previous
        panes[1].lastAccessed = .distantPast
        if let split { manager.dissolveSplit(split) }
        manager.togglePin(pin)
        let folder = manager.newFolder(with: [filed])
        pin.lastAccessed = .distantPast
        filed.lastAccessed = .distantPast
        manager.togglePin(pin)
        if let folder { manager.ungroup(folder) }
        manager.archiveStaleTabs()
        let kept = { (tab: BrowserTab) in manager.currentSpace.tabs.contains { $0 === tab } }
        record(
            "archive clock: an old tab unpinned or let out of its folder or split stays in the sidebar",
            folder != nil && split != nil && !pin.isPinned && kept(pin) && kept(filed) && kept(panes[1]),
            "unpinned \(kept(pin)), unfiled \(kept(filed)), unsplit \(kept(panes[1]))")

        let pairs = (0..<4).map {
            manager.newTab(url: URL(string: "https://archiveclock.selftest.example/pair\($0)")!, select: false, opensBar: false)
        }
        let closing = manager.createSplit(Array(pairs[0..<2]), anchor: pairs[0])
        let dragging = manager.createSplit(Array(pairs[2..<4]), anchor: pairs[2])
        manager.selectedTabID = previous
        pairs.forEach { $0.lastAccessed = .distantPast }
        manager.close(pairs[0])
        manager.moveTab(pairs[2], to: .section(.today), at: 0)
        manager.archiveStaleTabs()
        record(
            "archive clock: a pane closed or dragged out of an old split, and the pane left behind, stay in the sidebar",
            closing != nil && dragging != nil && kept(pairs[1]) && kept(pairs[2]) && kept(pairs[3]),
            "left \(kept(pairs[1])), dragged \(kept(pairs[2])), left by drag \(kept(pairs[3]))")
        pairs.dropFirst().forEach { manager.close($0) }

        let held = manager.newTab(url: URL(string: "https://archiveclock.selftest.example/held")!, select: false, opensBar: false)
        let other = TabManager(kind: .main, startingOn: manager.currentSpace.id)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BrowserWindows.shared.register(other, for: window)
        other.selectedTabID = held.id
        manager.selectedTabID = previous
        held.lastAccessed = .distantPast
        manager.archiveStaleTabs()
        let keptWhileShown = kept(held)
        window.close()
        manager.archiveStaleTabs()
        record(
            "archive clock: the page a closed second window showed stays in the sidebar",
            keptWhileShown && kept(held), "while shown \(keptWhileShown), after close \(kept(held))")
        manager.close(held)
    }

    /// a background tab still playing sound stays out of the stale-tab sweep
    static func testArchivePlaying(manager: TabManager) async {
        let profile = manager.currentProfile
        let hours = profile.archiveAfterHours
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true, opensBar: false)
        defer {
            profile.archiveAfterHours = hours
            manager.close(tab)
            manager.selectedTabID = previous
        }
        await load(tab, html: "<html><body></body></html>")
        await settle {
            (try? await tab.webView.evaluateJavaScript("window.__artemisMediaInstalled")) as? Bool == true
        }
        _ = try? await tab.webView.callAsyncJavaScript(silentLoop + " await a.play(); return true;", contentWorld: .page)
        await settle { tab.isPlayingMediaContent }
        manager.selectedTabID = previous
        let playing = tab.isPlayingMediaContent
        profile.archiveAfterHours = 1
        tab.lastAccessed = .distantPast
        manager.archiveStaleTabs()
        record(
            "archive sweep: a background tab playing sound stays in the sidebar",
            playing && manager.miniPlayer.tab !== tab && manager.currentSpace.tabs.contains { $0 === tab },
            "playing \(playing), mini-player \(manager.miniPlayer.tab === tab)")
        _ = try? await tab.webView.evaluateJavaScript("document.querySelector('audio').pause(); 0")
        await settle { !tab.isPlayingMediaContent }
        let stopped = !tab.isPlayingMediaContent
        manager.archiveStaleTabs()
        record(
            "archive sweep: a background tab that played past the archive time stays as it stops",
            stopped && manager.currentSpace.tabs.contains { $0 === tab }, "stopped \(stopped)")
    }
}
#endif
