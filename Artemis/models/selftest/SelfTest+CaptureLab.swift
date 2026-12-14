// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import WebKit

/// the app's side of the capture add-on's own tests
final class CaptureLabHost: CaptureLab {
    let manager: TabManager
    private var incognito: [ObjectIdentifier: TabManager] = [:]

    init(_ manager: TabManager) { self.manager = manager }

    private func tab(_ page: WKWebView) -> BrowserTab? { page.navigationDelegate as? BrowserTab }

    func record(_ name: String, _ ok: Bool, _ detail: String) { SelfTest.record(name, ok, detail) }

    func note(_ text: String) { SelfTest.note(text) }

    func page(selected: Bool) -> WKWebView { manager.newTab(url: nil, select: selected).webView }

    func privatePage() -> WKWebView? {
        let window = SelfTest.makeIncognito(from: manager)
        guard let page = window.currentSpace.tabs.first?.webView else {
            window.windowWillClose()
            return nil
        }
        incognito[ObjectIdentifier(page)] = window
        return page
    }

    func close(_ page: WKWebView) {
        if let window = incognito.removeValue(forKey: ObjectIdentifier(page)) { return window.windowWillClose() }
        tab(page).map { manager.close($0) }
    }

    func load(_ page: WKWebView, html: String, at base: String) async {
        guard let tab = tab(page) else { return }
        await SelfTest.load(tab, html: html, at: base)
    }

    func split(_ pages: [WKWebView]) -> () -> Void {
        let tabs = pages.compactMap(tab)
        let group = tabs.first.flatMap { manager.createSplit(tabs, anchor: $0) }
        return { [manager] in group.map(manager.dissolveSplit) }
    }

    var pixelCap: CGFloat { BrowserTab.capturePixelCap }

    func captures() async -> [(url: URL, source: URL?, isScreenshot: Bool)] {
        await CaptureLibrary.load().map { ($0.url, $0.source, $0.isScreenshot) }
    }

    var screenshotsFolder: URL? {
        get { CaptureLibrary.screenshotsFolder }
        set { CaptureLibrary.screenshotsFolder = newValue }
    }

    func showCaptures() -> () -> Void {
        let was = (manager.isLibraryOpen, manager.isSidebarCollapsed, UserDefaults.standard.object(forKey: LibraryMode.storageKey))
        manager.isSidebarCollapsed = false
        manager.openLibrary(.captures)
        return { [manager] in
            (manager.isLibraryOpen, manager.isSidebarCollapsed) = (was.0, was.1)
            UserDefaults.standard.set(was.2, forKey: LibraryMode.storageKey)
        }
    }

    func reveal(_ setting: String?) {
        guard let setting else { return SettingsSpotlight.shared.lit = nil }
        SettingID(rawValue: setting).map(SettingsSpotlight.shared.reveal)
    }
}

extension SelfTest {
    /// runs one of the capture add-on's own groups, adding it first
    static func testCapturePlugin(_ group: String, manager: TabManager) async {
        await Addons.shared.install(.capture)
        guard let tests: CaptureSelfTests = AddonPlugins.shared.service(.capture) else {
            return record("\(group): the Capture add-on is loaded, with its tests", false)
        }
        await tests.selfTest(group, in: CaptureLabHost(manager))
    }

    static func testCaptureOffer(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let shots = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-shots-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let saved = (CaptureLibrary.screenshotsFolder, defaults.object(forKey: CaptureLibrary.showsScreenshotsKey))
        let tab = manager.newTab(url: nil, select: true)
        defer {
            CaptureLibrary.screenshotsFolder = saved.0
            defaults.set(saved.1, forKey: CaptureLibrary.showsScreenshotsKey)
            try? FileManager.default.removeItem(at: shots)
            manager.close(tab)
        }
        await load(tab, html: "<html><title>Capture Offer</title><body style='margin:0;background:#fff'>page</body></html>", at: "https://capture.selftest.example/offer")
        let page = tab.webView
        await settle { page.window != nil && !page.bounds.isEmpty }
        guard let window = page.window else { return record("capture: the page is in a window", false) }
        var capture: CaptureService? { AddonPlugins.shared.service(.capture) }
        func picker() -> NSView? { page.subviews.first { String(describing: type(of: $0)) == "CapturePicker" } }
        manager.isCommandBarVisible = false
        window.makeKeyAndOrderFront(nil)
        func item(_ title: String, in menu: NSMenu?) -> (NSMenu, NSMenuItem)? {
            guard let menu else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu)
            for entry in menu.items {
                if entry.title == title { return (menu, entry) }
                if let found = item(title, in: entry.submenu) { return found }
            }
            return nil
        }
        await settle { item("Element or Area…", in: NSApp.mainMenu)?.1.isEnabled == true }
        let command = item("Element or Area…", in: NSApp.mainMenu)
        record(
            "capture: File › Capture has the picker on ⇧⌘2, beside Visible Area and Full Page",
            command.map { $0.1.keyEquivalent == "2" && $0.1.keyEquivalentModifierMask == [.command, .shift] && $0.1.isEnabled
                && $0.0.title == "Capture" && $0.0.items.map(\.title) == ["Element or Area…", "Visible Area", "Full Page"] } == true,
            command.map { "\($0.0.items.map(\.title)) \($0.1.keyEquivalent) enabled \($0.1.isEnabled)" } ?? "no such item")
        let hadCapture = Addons.shared.installed.contains(.capture)
        Addons.shared.uninstall(.capture)
        record(
            "capture: removed, its plug-in is stopped and its files are off the disk",
            capture == nil && !FileManager.default.fileExists(atPath: Addons.folder(.capture).path))
        let pins = Addons.manifest[.capture]
        Addons.manifest[.capture] = pins?.mapValues { .init(sha256: $0.sha256, size: $0.size, cdhash: String(repeating: "0", count: 40), kit: $0.kit) }
        await Addons.shared.install(.capture)
        record(
            "capture: a download that isn't the build the app pins is refused, and nothing of it is kept",
            pins != nil && capture == nil && !Addons.shared.installed.contains(.capture) && !Addons.added.contains(.capture)
                && !FileManager.default.fileExists(atPath: Addons.folder(.capture).path))
        Addons.manifest[.capture] = pins
        Addons.shared.uninstall(.capture)
        if let command { command.0.performActionForItem(at: command.0.index(of: command.1)) }
        await settle { manager.card == .addon(.capture) }
        record("capture: without the add-on its menu item offers Capture and puts nothing over the page", manager.card == .addon(.capture) && picker() == nil)
        func button(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
            guard depth < 60 else { return nil }
            let value = { (key: String) in e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            if value("accessibilityLabel") as? String == label, e.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) { return e }
            return (value("accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { button(label, in: $0, depth: depth + 1) } }.first
        }
        var add: NSObject?
        await settle { add = window.contentView.flatMap { button("Add", in: $0) }; return add != nil }
        _ = add?.perform(Selector(("accessibilityPerformPress")))
        await settle { picker() != nil }
        record(
            "capture: Add on that card adds Capture and starts the picker",
            Addons.shared.installed.contains(.capture) && manager.card == nil && picker() != nil, "button \(add != nil) card \(String(describing: manager.card))")
        capture?.pick(on: page)
        manager.card = nil
        if hadCapture { await Addons.shared.install(.capture) } else { Addons.shared.uninstall(.capture) }
        if let command { command.0.performActionForItem(at: command.0.index(of: command.1)) }
        await settle { picker() != nil }
        record("capture: its menu item puts the picker over the page", picker() != nil)
        capture?.pick(on: page)
        await settle { picker() == nil }
        record("capture: asking for the picker again takes it away", picker() == nil)

        // the Library, and macOS screenshots beside Artemis's own
        let pixel = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        func write(_ name: String, marked: Bool) -> URL {
            let url = shots.appendingPathComponent(name)
            try? pixel.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }?.write(to: url)
            if marked { setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", "1", 1, 0, 0) }
            return url
        }
        _ = write("Holiday.png", marked: false)
        let shot = write("Screenshot selftest.png", marked: true)
        CaptureLibrary.screenshotsFolder = shots
        defaults.set(true, forKey: CaptureLibrary.showsScreenshotsKey)
        var listed = await CaptureLibrary.load()
        record(
            "captures: the Library lists the screenshot folder's screenshots, and no other picture in it",
            listed.contains { $0.url.lastPathComponent == shot.lastPathComponent && $0.isScreenshot }
                && !listed.contains { $0.url.lastPathComponent == "Holiday.png" },
            listed.map(\.url.lastPathComponent).joined(separator: ", "))
        let changed = Task { () -> Bool in
            for await _ in CaptureLibrary.changes(in: CaptureLibrary.watched) { return true }
            return false
        }
        try? await Task.sleep(for: .milliseconds(200))
        let late = write("Screenshot later.png", marked: true)
        let heard = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await changed.value }
            group.addTask { try? await Task.sleep(for: .seconds(4)); return false }
            let first = await group.next() ?? false
            changed.cancel()
            return first
        }
        listed = await CaptureLibrary.load()
        record(
            "captures: a screenshot taken while the list is watched is noticed",
            heard && listed.contains { $0.url.lastPathComponent == late.lastPathComponent })
        defaults.set(false, forKey: CaptureLibrary.showsScreenshotsKey)
        listed = await CaptureLibrary.load()
        record(
            "captures: with the setting off the screenshot folder is neither read nor watched",
            !listed.contains(where: \.isScreenshot) && CaptureLibrary.watched == [CaptureLibrary.folder])
        defaults.set(true, forKey: CaptureLibrary.showsScreenshotsKey)
    }
}
#endif
