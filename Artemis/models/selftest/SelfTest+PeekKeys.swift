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
    /// what the window's keys and Peek buttons do while a Peek covers the page
    static func testPeekKeys(manager: TabManager) async {
        guard let served = serveLoopback(
            "<html><title>peeked</title><body>peeked page<a target=_blank href=/opened style='position:fixed;inset:0'></a></body></html>") else {
            return record("peek keys: the page is served", false)
        }
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
        }
        let target = URL(string: "http://127.0.0.1:\(served.port)/")!
        let base = URL(string: "https://selftest-peekkeys.example/")!
        let tab = manager.newTab(select: true, opensBar: false)
        defer {
            manager.closePeek()
            manager.close(tab)
        }
        await navigate(tab, to: base)

        manager.peek(target)
        await settle { manager.peekTab?.isLoading == false }
        manager.closeSelectedTab()
        record(
            "peek keys: ⌘W closes the Peek and leaves the tab behind it open",
            manager.peekTab == nil && manager.currentSpace.tabs.contains { $0.id == tab.id } && manager.selectedTabID == tab.id,
            "peek \(manager.peekTab != nil), tab open \(manager.currentSpace.tabs.contains { $0.id == tab.id })")

        let other = manager.newTab(select: false)
        await navigate(other, to: base.appendingPathComponent("other"))
        guard manager.createSplit([tab, other], anchor: tab) != nil else {
            manager.close(other)
            return record("peek keys: the split is made", false)
        }
        manager.selectedTabID = tab.id
        manager.peek(target)
        await settle { manager.peekTab?.isLoading == false }
        let promoted = manager.peekTab
        manager.splitPeekWithCurrent()
        let panes = manager.currentSpace.splitGroup(containing: tab.id)?.tabIDs ?? []
        record(
            "peek keys: Split with the current tab adds the Peek to the split on screen",
            Set(panes) == Set([tab.id, other.id, promoted?.id].compactMap { $0 }) && panes.count == 3,
            "\(panes.count) panes")
        if let promoted { manager.close(promoted) }
        manager.close(other)

        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("peek keys: the window is up", false)
        }
        manager.selectedTabID = tab.id
        manager.peek(target)
        await settle { manager.peekTab?.isLoading == false }
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        manager.isFindBarVisible = true
        defer { manager.isFindBarVisible = false }
        func field() -> NSTextView? {
            guard let editor = window.firstResponder as? NSTextView, let owner = editor.delegate as? NSTextField,
                (owner.placeholderAttributedString?.string ?? owner.placeholderString) == "Find on page"
            else { return nil }
            return editor
        }
        await settle(.seconds(2)) { field() != nil }
        if let field = field() {
            field.insertText("peeked", replacementRange: field.selectedRange())
        }
        var picked = ""
        await settle(.seconds(2)) {
            picked = (try? await manager.peekTab?.webView.evaluateJavaScript("window.getSelection().toString()")) as? String ?? ""
            return picked == "peeked"
        }
        record("peek keys: ⌘F finds in the Peek, not the page behind it", picked == "peeked", "'\(picked)'")

        manager.isFindBarVisible = false
        if let peek = manager.peekTab { window.makeFirstResponder(peek.webView) }
        manager.closePeek()
        await settle(.seconds(2)) { (window.firstResponder as? NSView)?.isDescendant(of: tab.webView) == true }
        record(
            "peek keys: closing the Peek hands the keyboard back to the page behind it",
            (window.firstResponder as? NSView)?.isDescendant(of: tab.webView) == true,
            "\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")

        var fronts: [String] = []
        var shown = true
        for click in ["click", "⇧⌘-click"] {
            manager.selectedTabID = tab.id
            manager.peek(target)
            await settle { manager.peekTab?.isLoading == false && manager.peekTab?.webView.window === window }
            let before = Set(manager.currentSpace.tabs.map(\.id))
            if click == "click" {
                await pressNatively(on: manager.peekTab?.webView)
            } else {
                manager.peekTab?.onOpenLink?(target.appendingPathComponent("front"), .foregroundTab)
            }
            await settle(.seconds(3)) { manager.currentSpace.tabs.contains { !before.contains($0.id) } && manager.peekTab == nil }
            let opened = manager.currentSpace.tabs.first { !before.contains($0.id) }
            fronts.append("\(click): opened \(opened != nil), selected \(manager.selectedTabID == opened?.id), peek open \(manager.peekTab != nil)")
            shown = shown && opened != nil && manager.selectedTabID == opened?.id && manager.peekTab == nil
            manager.closePeek()
            if let opened { manager.close(opened) }
        }
        record(
            "peek: a link the Peek opens in a front tab is shown, never selected unseen behind it",
            shown, fronts.joined(separator: "; "))
    }
}
#endif
