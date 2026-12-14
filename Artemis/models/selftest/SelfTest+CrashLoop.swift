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
    /// a page whose process keeps dying stops at the error page instead of reloading forever
    static func testCrashLoop(manager: TabManager) async {
        func reported() -> [String] { Diagnostics.recent.filter { $0.area == "webcontent" }.map(\.message) }
        let ended = BrowserTab()
        let before = reported().count
        for limit in 0...2 { ended.webView(ended.webView, processEndedWithReason: limit) }
        let afterLimits = reported().count
        for crash in 3...4 { ended.webView(ended.webView, processEndedWithReason: crash) }
        record(
            "crash loop: a process WebKit ended for its limits is not reported, a crashed one is, with its page kind",
            afterLimits == before
                && reported().suffix(from: before) == [
                    "web content process crashed: tab, in the background",
                    "web content process hit the crash limit: tab, in the background",
                ],
            "\(afterLimits - before) for limits, then \(reported().suffix(from: before))")
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        func settle() async {
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                if !tab.webView.isLoading { break }
            }
        }
        tab.webView.loadHTMLString(
            "<html><head><title>Crashy</title></head><body>page</body></html>",
            baseURL: URL(string: "https://crash.selftest.example/"))
        await settle()
        // the delegate is called directly: the `_killWebContentProcess` SPI takes the app down with it
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        record(
            "crashloop: a page on screen reloads after one crash",
            tab.webView.isLoading && tab.loadError == nil)
        await settle()
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        record(
            "crashloop: a second crash within a minute stops at the error page",
            tab.loadError == BrowserTab.crashLoopError && tab.lastAttemptedURL?.host() == "crash.selftest.example",
            tab.loadError ?? "nil")
        let page = NSHostingView(rootView: ErrorPage(tab: tab))
        page.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        page.layoutSubtreeIfNeeded()
        record("crashloop: the error page builds", page.fittingSize.height > 0)
        tab.retry()
        record("crashloop: Reload leaves the crash state", tab.loadError == nil)

        // a link or redirect fails inside WebKit, never passing through `load`
        let linked = BrowserTab()
        let dead = URL(string: "https://dead.selftest.example/next")!
        func fail(_ code: Int, at url: URL) {
            linked.webView(
                linked.webView, didFailProvisionalNavigation: nil,
                withError: NSError(domain: NSURLErrorDomain, code: code, userInfo: [NSURLErrorFailingURLErrorKey: url]))
        }
        fail(NSURLErrorCannotFindHost, at: dead)
        record(
            "errors: a failed link names the address that failed",
            linked.lastAttemptedURL == dead && linked.title == "dead.selftest.example",
            "\(linked.lastAttemptedURL?.absoluteString ?? "nil") \(linked.title)")
        fail(NSURLErrorCancelled, at: URL(string: "https://cancelled.selftest.example/")!)
        record("errors: a cancelled navigation moves nothing", linked.lastAttemptedURL == dead)

        guard let served = serveLoopback("<html><head><title>Shown</title></head><body>page</body></html>") else {
            return record("errors: serves a page to fail a link from", false)
        }
        defer { close(served.socket) }
        let erring = BrowserTab()
        let first = URL(string: "http://127.0.0.1:\(served.port)/first")!
        let shown = URL(string: "http://127.0.0.1:\(served.port)/shown")!
        for page in [first, shown] {
            erring.load(page)
            await SelfTest.settle(.seconds(5)) { erring.url == page && !erring.isLoading }
        }
        func failLink(in tab: BrowserTab) {
            tab.webView(
                tab.webView, didFailProvisionalNavigation: nil,
                withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, userInfo: [NSURLErrorFailingURLErrorKey: dead]))
        }
        let lone = BrowserTab()
        lone.load(first)
        await SelfTest.settle(.seconds(5)) { lone.url == first && !lone.isLoading }
        failLink(in: lone)
        let backOn = lone.canGoBack
        lone.goBack()
        record(
            "errors: Back is on over a failed link from a tab's first page, and returns to it",
            backOn && lone.loadError == nil && lone.url == first, "back \(backOn) error \(lone.loadError ?? "nil")")
        lone.stopLoading()
        failLink(in: erring)
        erring.goBack()
        await SelfTest.settle(.seconds(2)) { erring.loadError == nil && !erring.isLoading }
        record(
            "errors: Back from a failed link returns to the page it was on",
            erring.loadError == nil && erring.url == shown,
            "error \(erring.loadError ?? "nil"), at \(erring.url?.absoluteString ?? "nil")")
        failLink(in: erring)
        erring.reload()
        record(
            "errors: Reload on a failed link tries that link again",
            erring.requestedURL == dead && erring.loadError == nil, erring.requestedURL?.absoluteString ?? "nil")
        erring.stopLoading()
        let hidden = URL(string: "webkit-extension://selftest-unknown/secret.html")!
        erring.webView(
            erring.webView, didFailProvisionalNavigation: nil,
            withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorResourceUnavailable, userInfo: [NSURLErrorFailingURLErrorKey: hidden]))
        erring.reload()
        record(
            "errors: Reload never loads an extension page the failed link's page may not open",
            erring.lastAttemptedURL == hidden && erring.requestedURL != hidden,
            "requested \(erring.requestedURL?.absoluteString ?? "nil")")
        erring.stopLoading()
    }

    // MARK: - Reader
}
#endif
