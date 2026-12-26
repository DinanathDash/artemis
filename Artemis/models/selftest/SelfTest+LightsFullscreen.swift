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
            if let previousTab { manager.selectedTabID = previousTab }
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
        func enterFullScreenIfNeeded() async {
            guard !Task.isCancelled, !window.styleMask.contains(.fullScreen) else { return }
            var entered = false
            let enterObs = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { entered = true } }
            defer { NotificationCenter.default.removeObserver(enterObs) }
            becomeKey(window)
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { Task.isCancelled || (entered && window.styleMask.contains(.fullScreen)) }
        }
        func exitFullScreenIfNeeded() async {
            guard window.styleMask.contains(.fullScreen) else { return }
            var exited = false
            let obs = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { exited = true } }
            defer { NotificationCenter.default.removeObserver(obs) }
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { Task.isCancelled || (exited && !window.styleMask.contains(.fullScreen)) }
        }

        await enterFullScreenIfNeeded()
        guard !Task.isCancelled else { return }
        guard window.styleMask.contains(.fullScreen) else {
            record("fullscreen escape: window entered full screen", false)
            await exitFullScreenIfNeeded()
            return
        }

        defaults.set(false, forKey: WindowChrome.escExitsFullScreenKey)
        window.makeFirstResponder(tab.webView)
        await settle(.seconds(2)) {
            if Task.isCancelled { return true }
            guard window.firstResponder === tab.webView else { return false }
            return (try? await tab.webView.evaluateJavaScript("document.hasFocus()")) as? Bool == true
        }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        sendEsc()
        await settle(.seconds(2)) {
            if Task.isCancelled { return true }
            return ((try? await tab.webView.evaluateJavaScript("window.__up")) as? Int ?? 0) >= 1
        }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        let down = (try? await tab.webView.evaluateJavaScript("window.__down")) as? Int ?? 0
        let up = (try? await tab.webView.evaluateJavaScript("window.__up")) as? Int ?? 0
        record(
            "fullscreen escape: off keeps window full screen and delivers Esc to the page",
            window.styleMask.contains(.fullScreen) && down == 1 && up == 1,
            "fullScreen \(window.styleMask.contains(.fullScreen)) down \(down) up \(up)")

        window.makeFirstResponder(nil)
        await settle(.milliseconds(500)) { Task.isCancelled || window.firstResponder === window }
        var leaving = false
        do {
            let willExitObs = NotificationCenter.default.addObserver(
                forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { leaving = true } }
            defer { NotificationCenter.default.removeObserver(willExitObs) }
            sendEsc()
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        record(
            "fullscreen escape: off keeps window full screen when no view has focus",
            !leaving && window.styleMask.contains(.fullScreen),
            "leaving \(leaving) fullScreen \(window.styleMask.contains(.fullScreen))")

        // full-screen menu shortcut (🌐 F, or ⌃⌘F when Globe shortcuts are disabled) still exits full screen when Esc-to-exit is off
        await enterFullScreenIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        await settle(.seconds(1)) { Task.isCancelled || (NSApp.isActive && window.isKeyWindow) }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        var exitedByShortcut = false
        do {
            var willExitByShortcut = false
            let shortcutWillExitObs = NotificationCenter.default.addObserver(
                forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { willExitByShortcut = true } }
            let shortcutExitObs = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { exitedByShortcut = true } }
            defer {
                NotificationCenter.default.removeObserver(shortcutWillExitObs)
                NotificationCenter.default.removeObserver(shortcutExitObs)
            }
            func sendFullScreenShortcut(_ flags: CGEventFlags) {
                for keyDown in [true, false] {
                    guard let typed = CGEvent(keyboardEventSource: nil, virtualKey: 3, keyDown: keyDown) else { continue }
                    typed.flags = flags
                    guard let event = NSEvent(cgEvent: typed) else { continue }
                    if keyDown { NSApp.mainMenu.map { _ = AppDelegate.refresh($0, for: event) } }
                    NSApp.sendEvent(event)
                }
            }
            sendFullScreenShortcut(.maskSecondaryFn)
            await settle(.milliseconds(500)) {
                Task.isCancelled || willExitByShortcut || exitedByShortcut || !window.styleMask.contains(.fullScreen)
            }
            if !Task.isCancelled && !willExitByShortcut && !exitedByShortcut && window.styleMask.contains(.fullScreen) {
                sendFullScreenShortcut([.maskControl, .maskCommand])
            }
            await settle(.seconds(6)) {
                Task.isCancelled || (exitedByShortcut && !window.styleMask.contains(.fullScreen))
            }
        }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        record(
            "fullscreen escape: off still allows full-screen shortcut to exit",
            exitedByShortcut && !window.styleMask.contains(.fullScreen),
            "exited \(exitedByShortcut) fullScreen \(window.styleMask.contains(.fullScreen))")

        // green traffic light still exits full screen when Esc-to-exit is off
        await enterFullScreenIfNeeded()
        var exitedByGreen = false
        do {
            let greenExitObs = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { exitedByGreen = true } }
            defer { NotificationCenter.default.removeObserver(greenExitObs) }
            sidebarLights(window).last?.performClick(nil)
            await settle(.seconds(6)) {
                Task.isCancelled || (exitedByGreen && !window.styleMask.contains(.fullScreen))
            }
        }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        record(
            "fullscreen escape: off still allows green button to exit full screen",
            exitedByGreen && !window.styleMask.contains(.fullScreen),
            "exited \(exitedByGreen) fullScreen \(window.styleMask.contains(.fullScreen))")

        await enterFullScreenIfNeeded()
        defaults.set(true, forKey: WindowChrome.escExitsFullScreenKey)
        window.makeFirstResponder(tab.webView)
        await settle(.seconds(2)) { Task.isCancelled || window.firstResponder === tab.webView }
        guard !Task.isCancelled else {
            await exitFullScreenIfNeeded()
            return
        }
        var exited = false
        do {
            let exitObs = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
            ) { _ in MainActor.assumeIsolated { exited = true } }
            defer { NotificationCenter.default.removeObserver(exitObs) }
            sendEsc()
            await settle(.seconds(6)) {
                Task.isCancelled || (exited && !window.styleMask.contains(.fullScreen))
            }
        }
        record(
            "fullscreen escape: on exits window full screen on Esc",
            exited && !window.styleMask.contains(.fullScreen),
            "exited \(exited) fullScreen \(window.styleMask.contains(.fullScreen))")

        await exitFullScreenIfNeeded()
    }
}
#endif
