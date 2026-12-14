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
    /// the ⌘F bar's count, as VoiceOver reads it, across what the tab under it does
    static func testFindBar(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("find bar: the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func spoken(_ e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            let own = ["accessibilityLabel", "accessibilityValue"].compactMap { ax(e, $0) as? String }
            return own + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { spoken($0, depth: depth + 1) } ?? [] }
        }
        func count() -> String {
            window.contentView.map { spoken($0) }?.first { $0.wholeMatch(of: /\d+\/\d+/) != nil } ?? "none"
        }
        let base = URL(string: "https://selftest-findbar.example/")!
        let tab = manager.newTab(select: true, opensBar: false)
        defer {
            manager.isFindBarVisible = false
            manager.close(tab)
        }
        tab.webView.loadHTMLString("<html><body><p>foo</p><p>foo</p><p>foo</p></body></html>", baseURL: base)
        await settle { tab.url == base && !tab.isLoading }
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        manager.isFindBarVisible = true
        func field() -> NSTextView? {
            guard let editor = window.firstResponder as? NSTextView, let owner = editor.delegate as? NSTextField,
                (owner.placeholderAttributedString?.string ?? owner.placeholderString) == "Find on page"
            else { return nil }
            return editor
        }
        await settle(.seconds(2)) { field() != nil }
        func type(_ text: String) {
            guard let field = field() else { return }
            field.selectAll(nil)
            field.insertText(text, replacementRange: field.selectedRange())
        }
        guard field() != nil else {
            return record("find bar: the bar holds the keys", false)
        }
        type("foo")
        await settle(.seconds(2)) { count() == "1/3" }
        let first = count()

        let next = base.appendingPathComponent("next")
        tab.webView.loadHTMLString("<html><body><p>foo</p></body></html>", baseURL: next)
        await settle { tab.url == next && !tab.isLoading }
        await settle(.seconds(2)) { count() == "0/1" }
        manager.findNextRequest += 1
        await settle(.seconds(2)) { count() == "1/1" }
        record(
            "find bar: the count follows the tab to its next page", first == "1/3" && count() == "1/1",
            "\(first) then \(count())")

        let framed = base.appendingPathComponent("framed")
        tab.webView.loadHTMLString(
            "<html><body><iframe srcdoc='<p>needle</p><p>needle</p>'></iframe></body></html>", baseURL: framed)
        await settle { tab.url == framed && !tab.isLoading }
        try? await Task.sleep(for: .milliseconds(300))
        type("zzzq")
        await settle(.seconds(2)) { count() == "0/0" }
        let missing = count()
        type("needle")
        try? await Task.sleep(for: .milliseconds(500))
        var seen = [count()]
        for _ in 0..<2 {
            manager.findNextRequest += 1
            try? await Task.sleep(for: .milliseconds(300))
            seen.append(count())
        }
        record(
            "find bar: a match the page text can't count shows no impossible total",
            missing == "0/0" && seen.allSatisfy { $0 == "none" }, "\(missing), then \(seen)")
    }
}
#endif
