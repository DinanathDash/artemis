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
    static let demoSite = "artemisbrowser.app"

    /// the site then its release notes, as the window's only tabs, loaded and clear of the first visit's Home-icon card
    static func openDemoSite(_ manager: TabManager) async -> [BrowserTab] {
        let blank = manager.selectedTab
        var tabs: [BrowserTab] = []
        // the site's download page starts a download, so its release notes are the second tab
        for address in ["https://github.com/artemisbrowser/artemis/releases", "https://\(demoSite)/"] {
            let tab = manager.newTab(url: URL(string: address), select: true, opensBar: false)
            await settle(.seconds(20)) { tab.url?.host() != nil && !tab.isLoading }
            await settle(.seconds(3)) { manager.card != nil }
            if manager.card != nil {
                manager.card = nil
                tab.webView.reload()
                try? await Task.sleep(for: .milliseconds(500))
                await settle(.seconds(20)) { !tab.isLoading }
            }
            tabs.insert(tab, at: 0)
        }
        if let blank { manager.close(blank) }
        return tabs
    }

    /// `addondemos`, or `demo-<id>` for one: each add-on used as a person would, pointer and keys, on artemisbrowser.app,
    /// filmed to artemis-perf/addondemos/<id>.mp4 over ~/.cache/artemis/addon-videos/wallpaper.jpg.
    /// the pointer is drawn into the film; the Mac's own never moves
    static func stageAddonDemos(manager: TabManager, _ wanted: [Addons.ID]) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "addondemos")
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("addon demos: a browser window", false) }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let (catalogue, home, frame, had) = (Addons.catalogueURL, manager.currentSpace, window.frame, Addons.shared.installed)
        let space = manager.createSpace(
            name: "Artemis", icon: "moon.stars.fill", appearance: SpacePreset.all[0].appearance, profileID: manager.currentProfile.id)
        defer {
            Addons.catalogueURL = catalogue
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
        }
        // the site follows the system: light, so a Boost has something to darken
        NSApp.appearance = NSAppearance(named: .aqua)
        // the store's add-ons come from inside the lab, never the network
        Addons.catalogueURL = URL(string: "http://127.0.0.1:9/catalogue.json")
        let tabs = await openDemoSite(manager)
        manager.isCommandBarVisible = false
        let page = tabs[0]
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 508).rounded(), y: (area.midY - 320).rounded(), width: 1016, height: 641), display: true)
        // 1200 × 750: the window with the wallpaper showing round it
        let rect = window.frame.insetBy(dx: -92, dy: -54.5)
        let hand = DemoHand(at: CGPoint(x: rect.midX + 60, y: rect.midY - 40))
        /// a point in `tab`'s page, as fractions of it from its top left
        func spot(_ tab: BrowserTab, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let box = tab.webView.window?.convertToScreen(tab.webView.convert(tab.webView.bounds, to: nil)) ?? rect
            return CGPoint(x: box.minX + box.width * x, y: box.maxY - box.height * y)
        }
        func film(_ id: Addons.ID, on tab: BrowserTab, _ scene: () async -> Bool) async {
            guard wanted.contains(id) else { return }
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
            // an app behind another draws its windows dimmed, and its pages stop painting
            await settle(.seconds(20)) { NSApp.isActive && window.isKeyWindow }
            // a page paints a frame only while it shows: two of them, and the film opens on the page
            for _ in 0..<2 {
                _ = try? await tab.webView.callAsyncJavaScript("scrollTo(0, 0); await new Promise(done => requestAnimationFrame(done))", contentWorld: .page)
            }
            try? await Task.sleep(for: .milliseconds(400))
            let film = DemoFilm(of: rect, hand: hand, to: out.appending(path: "\(id.rawValue).mp4"))
            try? await Task.sleep(for: .milliseconds(700))
            let played = await scene() && NSApp.isActive
            let (size, seconds) = await film.finish()
            record(
                "addon demos: \(id.rawValue) plays through in front, in 8 to 16 s and under 2 MB", played && (8...16).contains(seconds) && (1...2_000_000).contains(size),
                "\(size) bytes, \(String(format: "%.1f", seconds)) s")
        }

        await film(.boosts, on: page) {
            await Addons.shared.install(.boosts)
            manager.boostPane = .style
            var done = await hand.click("Site settings")
            done = await hand.click("Create") && done
            await settle { manager.isBoostPanelVisible }
            done = await hand.click("Hide Sidebar") && done
            try? await Task.sleep(for: .milliseconds(300))
            done = await hand.click("Dark", trailing: true) && done
            try? await Task.sleep(for: .milliseconds(400))
            done = await hand.click("Teal") && done
            try? await Task.sleep(for: .milliseconds(400))
            done = await hand.click(segment: "Zap") && done
            done = await hand.click("Stays hidden on every visit") && done
            await settle { manager.isZapping }
            hand.page = page.webView
            await hand.click(at: spot(page, 0.3, 0.2))
            hand.page = nil
            try? await Task.sleep(for: .milliseconds(500))
            done = BoostStore.shared.boosts.contains { $0.host == demoSite && $0.zaps?.isEmpty == false && $0.style?.dark == true } && done
            done = await hand.click("Done") && done
            manager.endZap()
            return done
        }
        if wanted.contains(.boosts) {
            manager.isBoostPanelVisible = false
            manager.isSidebarCollapsed = false
            BoostStore.shared.boosts.filter { $0.host == demoSite }.forEach(BoostStore.shared.remove)
        }

        /// a point in `view`, as fractions of it from its top left
        func spot(in view: NSView, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let box = view.window?.convertToScreen(view.convert(view.bounds, to: nil)) ?? rect
            return CGPoint(x: box.minX + box.width * x, y: box.maxY - box.height * y)
        }

        await film(.capture, on: page) {
            await Addons.shared.install(.capture)
            guard let capture: CaptureService & CaptureSelfTests = AddonPlugins.shared.service(.capture) else { return false }
            let clipboard = capture.pasteboard
            capture.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-addondemos-\(UUID().uuidString)"))
            defer { capture.pasteboard = clipboard }
            await hand.move(to: spot(page, 0.5, 0.5))
            capture.pick(on: page.webView)
            await settle { page.webView.subviews.contains { String(describing: type(of: $0)) == "CapturePicker" } }
            await hand.drag(from: spot(page, 0.12, 0.06), to: spot(page, 0.88, 0.9))
            await settle(.seconds(8)) { capture.editor != nil }
            guard let editor = capture.editor else { return false }
            editor.window.setFrame(window.frame.insetBy(dx: 24, dy: 12), display: true)
            try? await Task.sleep(for: .milliseconds(400))
            var done = await hand.click("Arrow")
            await hand.drag(from: spot(in: editor.canvas, 0.72, 0.42), to: spot(in: editor.canvas, 0.56, 0.24))
            done = await hand.click("Shape") && done
            await hand.drag(from: spot(in: editor.canvas, 0.24, 0.46), to: spot(in: editor.canvas, 0.76, 0.86))
            done = await hand.click("Copy") && done
            try? await Task.sleep(for: .milliseconds(500))
            done = capture.editor?.marks == 2 && done
            editor.window.close()
            return done
        }

        await film(.webApps, on: page) {
            await Addons.shared.install(.webApps)
            var done = await hand.click("Site settings")
            done = await hand.click("More actions") && done
            done = await hand.click("Install as App…") && done
            await settle { window.attachedSheet != nil }
            await hand.type("Artemis")
            guard let sheet = window.attachedSheet, let install = sheet.defaultButtonCell?.controlView else { return false }
            let button = sheet.convertToScreen(install.convert(install.bounds, to: nil))
            await hand.click(at: CGPoint(x: button.midX, y: button.midY))
            if window.attachedSheet != nil { (install as? NSButton)?.performClick(nil) }
            await settle(.seconds(8)) { WebApps.shared.apps.contains { $0.url.host() == demoSite } }
            guard let app = WebApps.shared.apps.last(where: { $0.url.host() == demoSite }) else {
                window.attachedSheet.map(window.endSheet)
                return false
            }
            await settle(.seconds(8)) { WebApps.shared.window(of: app) != nil }
            let shell = WebApps.shared.window(of: app)
            shell?.setFrame(NSRect(x: window.frame.maxX - 700, y: window.frame.minY + 30, width: 680, height: 500), display: true)
            await settle(.seconds(12)) { BrowserWindows.shared.manager(for: shell)?.selectedTab?.isLoading == false }
            try? await Task.sleep(for: .milliseconds(900))
            if let shell { await hand.move(to: CGPoint(x: shell.frame.midX, y: shell.frame.midY)) }
            try? await Task.sleep(for: .milliseconds(900))
            done = shell != nil && done
            WebApps.shared.remove(app)
            shell?.close()
            return done
        }

        await film(.intelligence, on: page) {
            await Addons.shared.install(.intelligence)
            UserDefaults.standard.set(true, forKey: IntelligenceKeys.askPage)
            await hand.press("f", code: 3, [.command])
            await settle { manager.isFindBarVisible }
            var done = await hand.click("Ask about this page")
            await hand.type("What makes Artemis different?")
            await hand.press("\r", code: 36)
            try? await Task.sleep(for: .seconds(8))
            done = manager.isFindBarVisible && done
            manager.isFindBarVisible = false
            UserDefaults.standard.removeObject(forKey: IntelligenceKeys.askPage)
            return done
        }

        let enabled = UserDefaults.standard.object(forKey: AgentTask.enabledKey)
        await film(.agent, on: page) {
            await Addons.shared.install(.agent)
            UserDefaults.standard.set(true, forKey: AgentTask.enabledKey)
            let chat = AgentChat(
                id: UUID(), name: "What's new in Artemis", space: space.id, updated: Date(),
                entries: [
                    .init(kind: .user, text: "What changed in the latest Artemis release? Put the short version here."),
                    .init(kind: .step, text: "Read artemisbrowser.app", act: "take_snapshot"),
                    .init(kind: .step, text: "Opened github.com/artemisbrowser/artemis/releases", act: "open_tab"),
                    .init(kind: .agent, text: "The notes are on GitHub. To read all of **1.1** I need to open its full entry."),
                ])
            var done = await hand.click("Hide Sidebar")
            manager.openAgentChat(chat)
            guard let task = manager.agentTask else { return false }
            try? await Task.sleep(for: .milliseconds(900))
            let asking = Task { await task.ask("Click link \"Artemis 1.1\"", "github.com/artemisbrowser/artemis/releases", always: true) }
            done = await hand.click("Allow this action") && done
            _ = await asking.value
            try? await Task.sleep(for: .milliseconds(600))
            done = await hand.click("Chats") && done
            try? await Task.sleep(for: .milliseconds(900))
            done = await hand.click("Back") && done
            try? await Task.sleep(for: .milliseconds(600))
            task.questions.forEach { task.answer($0, .refuse) }
            manager.endAgent()
            AgentChats.shared.delete(chat.id, in: BrowserCore.shared.profile(of: space))
            manager.isSidebarCollapsed = false
            return done
        }
        UserDefaults.standard.set(enabled, forKey: AgentTask.enabledKey)

        await film(.devTools, on: page) {
            await Addons.shared.install(.devTools)
            await hand.press("i", code: 34, [.option, .command])
            try? await Task.sleep(for: .seconds(2))
            await hand.click(at: spot(page, 0.3, 0.2))
            try? await Task.sleep(for: .milliseconds(700))
            await hand.move(to: CGPoint(x: window.frame.midX, y: window.frame.minY + 120))
            try? await Task.sleep(for: .seconds(1))
            let toggle = AddonPlugins.shared.commands.first { $0.owner == .devTools }?.command.run
            toggle?(page.webView)
            return toggle != nil
        }
        for id in Addons.ID.offered where !had.contains(id) { Addons.shared.uninstall(id) }
    }
}

/// the lab's visible windows from the front, popovers and alerts among them
@MainActor private var demoWindows: [NSWindow] {
    (NSWindow.windowNumbers(options: []) ?? []).compactMap { NSApp.window(withWindowNumber: $0.intValue) }.filter(\.isVisible)
}

/// the lab's own windows within `rect` (AppKit screen points), clear where there is none; nothing else on screen is in it
@MainActor func imageOwnWindows(in rect: NSRect) -> CGImage? {
    typealias CreateImage = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    var ids = demoWindows.map { UnsafeRawPointer(bitPattern: $0.windowNumber) }
    let area = CGRect(x: rect.minX, y: NSScreen.screens[0].frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    return dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray").map { unsafeBitCast($0, to: CreateImage.self) }?(
        area, CFArrayCreate(nil, &ids, ids.count, nil), 0)?.takeRetainedValue()
}

/// a pointer and keyboard worked at a person's pace: synthesized events for the lab's own windows
@MainActor final class DemoHand {
    /// AppKit screen points
    private(set) var at: CGPoint
    private(set) var isDown = false
    /// the page under the pointer, while the scene has it over one
    var page: WKWebView?

    init(at point: CGPoint) { at = point }

    private func pause(_ range: ClosedRange<Int>) async { try? await Task.sleep(for: .milliseconds(Int.random(in: range))) }

    private func send(_ type: NSEvent.EventType, clicks: Int = 0) {
        if let page, let window = page.window {
            // a page is hit in another process, and only hears the real pointer: it gets the DOM events
            let spot = page.convert(window.convertPoint(fromScreen: at), from: nil)
            let names = type == .leftMouseUp ? ["mouseup", "click"] : type == .leftMouseDown ? ["mousedown"] : ["mousemove"]
            let y = page.isFlipped ? spot.y : page.bounds.height - spot.y
            page.evaluateJavaScript("""
                for (const name of \(names)) document.elementFromPoint(\(spot.x), \(y))?.dispatchEvent(
                  new MouseEvent(name, { clientX: \(spot.x), clientY: \(y), bubbles: true, cancelable: true, view: window }))
                """)
            return
        }
        guard let window = demoWindows.first(where: { !$0.ignoresMouseEvents && $0.frame.contains(at) }) else { return }
        let spot = CGPoint(x: at.x - window.frame.minX, y: at.y - window.frame.minY)
        guard let event = NSEvent.mouseEvent(
            with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)
        else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// flicks there along a slight curve, fast then easing in, a little past it and back
    func move(to target: CGPoint) async {
        let from = at, distance = hypot(target.x - from.x, target.y - from.y)
        guard distance > 2 else { return }
        let along = CGPoint(x: (target.x - from.x) / distance, y: (target.y - from.y) / distance)
        let bow = distance * CGFloat.random(in: 0.04...0.1) * (Bool.random() ? 1 : -1)
        let past = min(distance * 0.03, 5)
        let over = CGPoint(x: target.x + along.x * past, y: target.y + along.y * past)
        let bend = CGPoint(x: (from.x + over.x) / 2 - along.y * bow, y: (from.y + over.y) / 2 + along.x * bow)
        // 250 to 400 ms in all
        let steps = Int(min(0.2 + Double(distance) / 2500, 0.35) * 60)
        for step in 1...steps {
            let t = 1 - Double(step) / Double(steps), e = CGFloat(1 - t * t * t), u = 1 - e
            at = CGPoint(x: u * u * from.x + 2 * u * e * bend.x + e * e * over.x, y: u * u * from.y + 2 * u * e * bend.y + e * e * over.y)
            send(isDown ? .leftMouseDragged : .mouseMoved)
            try? await Task.sleep(for: .milliseconds(16))
        }
        for step in 1...3 {
            let e = CGFloat(step) / 3
            at = CGPoint(x: over.x + (target.x - over.x) * e, y: over.y + (target.y - over.y) * e)
            send(isDown ? .leftMouseDragged : .mouseMoved)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    func click(at target: CGPoint) async {
        await move(to: target)
        await pause(120...200)
        isDown = true
        send(.leftMouseDown, clicks: 1)
        await pause(70...110)
        send(.leftMouseUp, clicks: 1)
        isDown = false
        await pause(160...260)
    }

    /// presses at `start`, pulls to `end` and lets go
    func drag(from start: CGPoint, to end: CGPoint) async {
        await move(to: start)
        await pause(120...200)
        isDown = true
        send(.leftMouseDown, clicks: 1)
        await pause(60...100)
        for step in 1...26 {
            let t = 1 - Double(step) / 26, e = CGFloat(1 - t * t * t)
            at = CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e)
            send(.leftMouseDragged)
            try? await Task.sleep(for: .milliseconds(16))
        }
        await pause(60...100)
        send(.leftMouseUp, clicks: 1)
        isDown = false
        await pause(160...260)
    }

    /// clicks the control labelled `label` once it shows: its middle, or its switch at its trailing end
    func click(_ label: String, trailing: Bool = false) async -> Bool {
        await SelfTest.settle(.seconds(3)) { Self.frame(of: label) != nil }
        guard let frame = Self.frame(of: label) else {
            SelfTest.emit("demo: no \(label) among \(Self.names())")
            return false
        }
        await click(at: CGPoint(x: trailing && frame.width > 80 ? frame.maxX - 24 : frame.midX, y: frame.midY))
        return true
    }

    private static func names() -> [String] {
        func walk(_ e: NSObject, _ depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            let own = ["accessibilityLabel", "accessibilityTitle"].compactMap { e.responds(to: Selector(($0))) ? e.value(forKey: $0) as? String : nil }
            let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return own.filter { !$0.isEmpty } + children.compactMap { $0 as? NSObject }.flatMap { walk($0, depth + 1) }
        }
        return demoWindows.compactMap(\.contentView).flatMap { walk($0) }
    }

    /// where the element labelled or titled `name`, or starting with it, is on screen, in a visible window
    static func frame(of name: String, prefix: Bool = false) -> NSRect? {
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return [e] + children.compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        let found = demoWindows.compactMap(\.contentView).lazy.flatMap { elements($0) }.first { element in
            ["accessibilityLabel", "accessibilityTitle"].contains { key in
                guard element.responds(to: Selector((key))), let label = element.value(forKey: key) as? String else { return false }
                return prefix ? label.hasPrefix(name) : label == name
            }
        }
        return (found?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
    }

    /// clicks the segment titled `title` of a segmented control in a visible window
    func click(segment title: String) async -> Bool {
        func controls(_ view: NSView) -> [NSSegmentedControl] { ((view as? NSSegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap(controls) }
        for window in demoWindows {
            for control in window.contentView.map(controls) ?? [] {
                guard let index = (0..<control.segmentCount).first(where: { control.label(forSegment: $0) == title }) else { continue }
                let width = control.bounds.width / CGFloat(control.segmentCount)
                let box = control.convert(NSRect(x: width * CGFloat(index), y: 0, width: width, height: control.bounds.height), to: nil)
                let onScreen = window.convertToScreen(box)
                await click(at: CGPoint(x: onScreen.midX, y: onScreen.midY))
                return true
            }
        }
        return false
    }

    /// one key, with its modifiers held around it
    func press(_ key: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) async {
        if !flags.isEmpty { await pause(90...160) }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                keyCode: code)
            {
                NSApp.sendEvent(event)
            }
            await pause(50...90)
        }
    }

    /// typed a key at a time, 60 to 120 ms apart
    func type(_ text: String) async {
        for character in text {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: String(character),
                    charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0
                ).map(NSApp.sendEvent)
            }
            await pause(60...120)
        }
    }
}

/// the lab's own windows in a screen rect, over the wallpaper and with the hand's pointer drawn in, as 1200 × 750 H.264 at 30 frames a second
@MainActor private final class DemoFilm {
    private let writer: AVAssetWriter?
    private let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1200, AVVideoHeightKey: 750,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 900_000, AVVideoMaxKeyFrameIntervalKey: 90],
        ])
    private var filming: Task<Void, Never>?
    private let began = ContinuousClock.now

    /// `rect` is in AppKit screen points
    init(of rect: NSRect, hand: DemoHand, to file: URL) {
        try? FileManager.default.removeItem(at: file)
        writer = try? AVAssetWriter(outputURL: file, fileType: .mp4)
        let frames = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1200,
                kCVPixelBufferHeightKey as String: 750,
            ])
        input.expectsMediaDataInRealTime = true
        writer?.add(input)
        writer?.startWriting()
        writer?.startSession(atSourceTime: .zero)
        let arrow = NSCursor.arrow, pointer = arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let scale = 1200 / rect.width
        let wallpaper = NSImage(contentsOfFile: NSHomeDirectory() + "/.cache/artemis/addon-videos/wallpaper.jpg")?
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
        filming = Task { [input, began] in
            while !Task.isCancelled, ContinuousClock.now - began < .seconds(17) {
                var buffer: CVPixelBuffer?
                if input.isReadyForMoreMediaData, let pool = frames.pixelBufferPool,
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
                    let image = imageOwnWindows(in: rect)
                {
                    CVPixelBufferLockBaseAddress(buffer, [])
                    let context = CGContext(
                        data: CVPixelBufferGetBaseAddress(buffer), width: 1200, height: 750, bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                    if let wallpaper {
                        let fill = max(1200 / CGFloat(wallpaper.width), 750 / CGFloat(wallpaper.height))
                        let (wide, tall) = (CGFloat(wallpaper.width) * fill, CGFloat(wallpaper.height) * fill)
                        context?.draw(wallpaper, in: CGRect(x: (1200 - wide) / 2, y: (750 - tall) / 2, width: wide, height: tall))
                    }
                    context?.draw(image, in: CGRect(x: 0, y: 0, width: 1200, height: 750))
                    if let context, let pointer {
                        // drawn half as large again as the system's, a touch smaller while pressed
                        let grown = scale * (hand.isDown ? 1.3 : 1.5), size = arrow.image.size
                        let tip = CGPoint(x: (hand.at.x - rect.minX) * scale, y: (hand.at.y - rect.minY) * scale)
                        if hand.isDown {
                            context.setFillColor(CGColor(gray: 0.5, alpha: 0.35))
                            context.fillEllipse(in: CGRect(x: tip.x - 16, y: tip.y - 16, width: 32, height: 32))
                        }
                        context.draw(
                            pointer,
                            in: CGRect(
                                x: tip.x - arrow.hotSpot.x * grown, y: tip.y - (size.height - arrow.hotSpot.y) * grown, width: size.width * grown,
                                height: size.height * grown))
                    }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    let elapsed = ContinuousClock.now - began
                    frames.append(buffer, withPresentationTime: CMTime(seconds: Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds), preferredTimescale: 600))
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    /// the file's size and length once it is written, its last scene held a moment first
    func finish() async -> (bytes: Int, seconds: Double) {
        try? await Task.sleep(for: .seconds(2))
        let elapsed = ContinuousClock.now - began
        filming?.cancel()
        await filming?.value
        input.markAsFinished()
        await writer?.finishWriting()
        let size = (try? writer?.outputURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return (size, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }
}
#endif
