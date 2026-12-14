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
    /// the other half: does a real page's text actually reach the index?
    static func testFullTextCapture(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasEnabled = defaults.bool(forKey: FullTextIndex.enabledKey)
        defaults.set(true, forKey: FullTextIndex.enabledKey)
        defer { defaults.set(wasEnabled, forKey: FullTextIndex.enabledKey) }

        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        let marker = "quokka" + "bellwether"
        let html = """
            <html><head><title>Index Capture</title>
            <script>var noise = "scriptsAreNotProse";</script>
            <style>.x { color: red }</style></head>
            <body><h1>Capture</h1><p>\(marker) appears exactly once in the prose, and
            this paragraph is long enough to clear the two-hundred-character floor that
            keeps navigation bars and loading spinners out of the index entirely, which
            is the sort of thing that would otherwise fill it with nothing.</p></body></html>
            """
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://capture.fulltext.example/"))
        // the indexer waits 1.5s after the page settles
        var hits: [PageTextHit] = []
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(400))
            hits = await manager.currentProfile.pageIndex.search(marker)
            if !hits.isEmpty { break }
        }
        record(
            "fulltext: a real page's text reaches the index", !hits.isEmpty,
            hits.first?.url.absoluteString ?? "never indexed")
        let scriptHits = await manager.currentProfile.pageIndex.search("scriptsAreNotProse")
        record("fulltext: script and style contents are skipped", scriptHits.isEmpty)
        let pushed = URL(string: "https://capture.fulltext.example/pushed")!
        let pushedMarker = "wombat" + "lighthouse"
        _ = try? await tab.webView.evaluateJavaScript(
            """
            history.pushState({}, '', '/pushed');
            document.body.innerHTML = '<p>\(pushedMarker) ' + 'words enough to clear the floor of the index. '.repeat(8) + '</p>';
            setTimeout(() => { document.title = 'Loading' }, 100);
            setTimeout(() => { document.title = 'Pushed Capture' }, 300); 0
            """)
        var pushedHits: [PageTextHit] = []
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(400))
            pushedHits = await manager.currentProfile.pageIndex.search(pushedMarker)
            if !pushedHits.isEmpty { break }
        }
        let pushedHistory = manager.history.entries.first { $0.url == pushed }?.title
        record(
            "fulltext: a page reached by pushState is indexed and kept in history under its final title",
            pushedHits.first?.url == pushed && pushedHits.first?.title == "Pushed Capture" && pushedHistory == "Pushed Capture",
            "index \(pushedHits.first?.title ?? "none"), history \(pushedHistory ?? "none")")
        _ = try? await tab.webView.evaluateJavaScript("document.title = 'Flash'; 0")
        try? await Task.sleep(for: .milliseconds(500))
        let flashed = manager.history.entries.first { $0.url == pushed }?.title
        record("fulltext: a title a pushed page takes once settled leaves its history entry alone", flashed == "Pushed Capture", flashed ?? "none")
        manager.history.forget { $0.url.host() == "capture.fulltext.example" }
        await recordLockableSpaceSkipsIndex(manager: manager, html: html.replacing(marker, with: "vault" + marker))
        await recordLockablePurge(manager: manager)
        await manager.currentProfile.pageIndex.clear(since: Date(timeIntervalSinceNow: -300))
    }

    /// a page read in a space that asks for Touch ID never reaches the index, even while it is open
    private static func recordLockableSpaceSkipsIndex(manager: TabManager, html: String) async {
        let vault = Space(name: "SelfTest Locked Index", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        SpaceLock.shared.requireUnlock(for: vault)
        let tab = manager.newTab(url: nil, select: false, in: vault)
        defer {
            manager.close(tab)
            manager.spaces.removeAll { $0 === vault }
        }
        let page = URL(string: "https://vault.fulltext.example/")!
        tab.webView.loadHTMLString(html, baseURL: page)
        var loaded = false
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(400))
            loaded = loaded || tab.url == page
        }
        let hits = await manager.currentProfile.pageIndex.search("vault" + "quokkabellwether")
        record(
            "fulltext: a page in a space that asks for Touch ID is never indexed", loaded && hits.isEmpty,
            "loaded \(loaded), hits \(hits.map(\.url.absoluteString))")
    }

    /// text indexed from a lockable space before the guard is dropped once; an open space's stays
    private static func recordLockablePurge(manager: TabManager) async {
        let vault = Space(name: "SelfTest Purge Vault", icon: "lock.fill", profileID: manager.currentProfile.id)
        let open = Space(name: "SelfTest Purge Open", icon: "folder", profileID: manager.currentProfile.id)
        manager.spaces += [vault, open]
        SpaceLock.shared.requireUnlock(for: vault)
        let hidden = URL(string: "https://vault.purge.example/")!, kept = URL(string: "https://open.purge.example/")!
        let index = manager.currentProfile.pageIndex, defaults = UserDefaults.standard
        let wasPurged = defaults.bool(forKey: TabManager.lockablePageTextPurgedKey)
        defer {
            defaults.set(wasPurged, forKey: TabManager.lockablePageTextPurgedKey)
            manager.history.forget { $0.url.host()?.hasSuffix("purge.example") == true }
            manager.spaces.removeAll { $0 === vault || $0 === open }
        }
        manager.history.merge([
            HistoryEntry(url: hidden, title: "Vault", lastVisited: Date(), visitCount: 1, spaces: [vault.id]),
            HistoryEntry(url: kept, title: "Open", lastVisited: Date(), visitCount: 1, spaces: [open.id]),
        ])
        await index.record(url: hidden, title: "Vault", body: "purgevaultnumbat")
        await index.record(url: kept, title: "Open", body: "purgeopennumbat")
        defaults.set(false, forKey: TabManager.lockablePageTextPurgedKey)
        await manager.purgeLockablePageText()
        let gone = await index.search("purgevaultnumbat").isEmpty, stays = await !index.search("purgeopennumbat").isEmpty
        record(
            "fulltext: text indexed from a lockable space is purged once, an open space's stays",
            gone && stays && defaults.bool(forKey: TabManager.lockablePageTextPurgedKey), "vault gone \(gone), open stays \(stays)")

        await index.record(url: kept, title: "Open", body: "purgeopennumbat")
        SpaceLock.shared.requireUnlock(for: open)
        var forgotten = false
        await settle { forgotten = await index.search("purgeopennumbat").isEmpty; return forgotten }
        record("fulltext: turning on Touch ID for a space drops the text already indexed from it", forgotten)
    }

    // MARK: - Passwords and passkeys
}
#endif
