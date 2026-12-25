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
    /// a real fullscreen round trip: no sampled frame of the exit shows a real button outside the
    /// sidebar's mount
    static func testLightsFullscreen() async {
        guard let window = mainWindow(), let close = lightMount(window)?.windowButtons.first else {
            return record("lights fullscreen: window and close button exist", false)
        }
        becomeKey(window)
        window.toggleFullScreen(nil)
        await settle(.seconds(5)) { window.styleMask.contains(.fullScreen) && !close.isHidden }
        try? await Task.sleep(for: .seconds(1))
        let copies = sidebarLights(window)
        record(
            "lights fullscreen: the window's own set shows in its titlebar, the sidebar's stays, minimise off",
            window.styleMask.contains(.fullScreen) && !close.isHidden && copies.count == 3 && copies[1].isEnabled == false,
            "fullscreen \(window.styleMask.contains(.fullScreen)) own hidden \(close.isHidden) "
                + "\(copies.count) in the sidebar, enabled \(copies.map(\.isEnabled))")
        // the sidebar's green button leaves fullscreen
        copies.last?.performClick(nil)
        var samples = 0
        var strays = 0
        var settledAt: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            samples += 1
            if window.styleMask.contains(.fullScreen), !close.isHidden, samples > 1 { strays += 1 }
            if !window.styleMask.contains(.fullScreen), settledAt == nil { settledAt = .now }
            if let settledAt, ContinuousClock.now - settledAt > .milliseconds(600) { break }
            try? await Task.sleep(for: .milliseconds(8))
        }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { !window.styleMask.contains(.fullScreen) }
        }
        record(
            "lights fullscreen: the sidebar's green button leaves, showing one set throughout",
            strays == 0 && settledAt != nil && close.isHidden && sidebarLights(window).count == 3,
            "\(strays) of \(samples) samples with both sets, exited \(settledAt != nil), own hidden after \(close.isHidden)")
    }

    /// with `escExitsFullScreen` off, Esc reaches the page and leaves macOS window full screen
    /// intact; with it on (default), Esc exits window full screen
    static func testFullScreenEscape(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("fullscreen escape: browser window exists", false)
        }
        let defaults = UserDefaults.standard
        let prior = defaults.object(forKey: WindowChrome.escExitsFullScreenKey)
        let previousTab = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true, opensBar: false)
        manager.isCommandBarVisible = false
        await load(tab, html: """
            <title>esc</title><script>
            window.__down = 0; window.__up = 0;
            addEventListener('keydown', e => { if (e.key === 'Escape') window.__down++; });
            addEventListener('keyup', e => { if (e.key === 'Escape') window.__up++; });
            </script>
            """)
        defer {
            if let prior {
                defaults.set(prior, forKey: WindowChrome.escExitsFullScreenKey)
            } else {
                defaults.removeObject(forKey: WindowChrome.escExitsFullScreenKey)
            }
            tab.webView.stopLoading()
            manager.close(tab)
            manager.selectedTabID = previousTab
        }
        func sendEsc() {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let esc = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
                else { continue }
                NSApp.sendEvent(esc)
            }
        }
        func exitFullScreenIfNeeded() async {
            guard window.styleMask.contains(.fullScreen) else { return }
            var exited = false
            let obs = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { exited = true } }
            defer { NotificationCenter.default.removeObserver(obs) }
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { exited && !window.styleMask.contains(.fullScreen) }
        }

        if !window.styleMask.contains(.fullScreen) {
            var entered = false
            let enterObs = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { entered = true } }
            becomeKey(window)
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { entered && window.styleMask.contains(.fullScreen) }
            NotificationCenter.default.removeObserver(enterObs)
        }
        guard window.styleMask.contains(.fullScreen) else {
            record("fullscreen escape: window entered full screen", false)
            await exitFullScreenIfNeeded()
            return
        }

        defaults.set(false, forKey: WindowChrome.escExitsFullScreenKey)
        window.makeFirstResponder(tab.webView)
        await settle(.seconds(2)) {
            guard window.firstResponder === tab.webView else { return false }
            return (try? await tab.webView.evaluateJavaScript("document.hasFocus()")) as? Bool == true
        }
        sendEsc()
        await settle(.seconds(2)) {
            ((try? await tab.webView.evaluateJavaScript("window.__up")) as? Int ?? 0) >= 1
        }
        try? await Task.sleep(for: .milliseconds(500))
        let down = (try? await tab.webView.evaluateJavaScript("window.__down")) as? Int ?? 0
        let up = (try? await tab.webView.evaluateJavaScript("window.__up")) as? Int ?? 0
        record(
            "fullscreen escape: off keeps window full screen and delivers Esc to the page",
            window.styleMask.contains(.fullScreen) && down == 1 && up == 1,
            "fullScreen \(window.styleMask.contains(.fullScreen)) down \(down) up \(up)")

        window.makeFirstResponder(nil)
        await settle(.milliseconds(500)) { window.firstResponder === window }
        var leaving = false
        let willExitObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main
        ) { _ in MainActor.assumeIsolated { leaving = true } }
        sendEsc()
        try? await Task.sleep(for: .milliseconds(500))
        NotificationCenter.default.removeObserver(willExitObs)
        record(
            "fullscreen escape: off keeps window full screen when no view has focus",
            !leaving && window.styleMask.contains(.fullScreen),
            "leaving \(leaving) fullScreen \(window.styleMask.contains(.fullScreen))")

        defaults.set(true, forKey: WindowChrome.escExitsFullScreenKey)
        window.makeFirstResponder(tab.webView)
        await settle(.seconds(2)) { window.firstResponder === tab.webView }
        var exited = false
        let exitObs = NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
        ) { _ in MainActor.assumeIsolated { exited = true } }
        sendEsc()
        await settle(.seconds(6)) { exited && !window.styleMask.contains(.fullScreen) }
        NotificationCenter.default.removeObserver(exitObs)
        record(
            "fullscreen escape: on exits window full screen on Esc",
            exited && !window.styleMask.contains(.fullScreen),
            "exited \(exited) fullScreen \(window.styleMask.contains(.fullScreen))")

        await exitFullScreenIfNeeded()
    }
}
#endif
