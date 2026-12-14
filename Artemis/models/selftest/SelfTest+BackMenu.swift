// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the sidebar's back button over three local pages: its menu, choosing from it, a hold and a plain click
    static func testBackMenu(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("backmenu: the browser window is up", false)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "selftest-backmenu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pages = ["Alpha", "Bravo", "Charlie"].map { name in
            let page = folder.appending(path: "\(name).html")
            try? Data("<html><title>\(name)</title><body>\(name)</body></html>".utf8).write(to: page)
            return page
        }
        let (selected, collapsed) = (manager.selectedTabID, manager.isSidebarCollapsed)
        manager.isSidebarCollapsed = false
        let tab = manager.newTab(url: nil, select: true)
        defer {
            HistoryMenu.shown?.cancelTracking()
            manager.close(tab)
            manager.selectedTabID = selected
            manager.isSidebarCollapsed = collapsed
            try? FileManager.default.removeItem(at: folder)
        }
        becomeKey(window)
        for page in pages {
            tab.webView.loadFileURL(page, allowingReadAccessTo: folder)
            await settle(.seconds(5)) { tab.url == page && !tab.isLoading && tab.title == page.deletingPathExtension().lastPathComponent }
        }
        let name = { tab.url?.deletingPathExtension().lastPathComponent ?? "none" }
        let titles = { (menu: NSMenu?) in menu?.items.map { $0.isSeparatorItem ? "—" : $0.title } ?? [] }

        let back = HistoryMenu.menu(for: tab, forward: false, in: manager)
        record(
            "backmenu: after three pages the back menu lists the two before, most recent first, then Show Full History",
            titles(back) == ["Bravo", "Alpha", "—", "Show Full History"], "\(titles(back))")

        back?.performActionForItem(at: 1)
        await settle(.seconds(5)) { name() == "Alpha" && !tab.isLoading }
        let forward = HistoryMenu.menu(for: tab, forward: true, in: manager)
        record(
            "backmenu: choosing the oldest lands there, and forward then lists the two after it",
            name() == "Alpha" && titles(forward) == ["Bravo", "Charlie", "—", "Show Full History"],
            "at \(name()), forward \(titles(forward))")

        tab.go(to: tab.webView.backForwardList.forwardList.last)
        await settle(.seconds(5)) { name() == "Charlie" && tab.canGoBack && !tab.isLoading }

        func anchors(in view: NSView) -> [HistoryMenuAnchorView] {
            (view as? HistoryMenuAnchorView).map { [$0] } ?? view.subviews.flatMap(anchors)
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard let button = window.contentView.map(anchors)?.first(where: { !$0.history.isForward && !$0.isHiddenOrHasHiddenAncestor }) else {
            return record("backmenu: the sidebar's back button is up", false)
        }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }

        mouse(.leftMouseDown)
        var opened: [String] = []
        await settle(.seconds(3)) {
            opened = titles(HistoryMenu.shown)
            return !opened.isEmpty
        }
        let duringHold = name()
        HistoryMenu.shown?.cancelTracking()
        try? await Task.sleep(for: .milliseconds(300))
        mouse(.leftMouseUp)
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "backmenu: holding the back button opens the menu, and neither the hold nor its release goes back",
            opened.first == "Bravo" && duringHold == "Charlie" && name() == "Charlie",
            "menu \(opened), during \(duringHold), after \(name())")

        mouse(.leftMouseDown)
        mouse(.leftMouseUp)
        await settle(.seconds(5)) { name() == "Bravo" && !tab.isLoading }
        try? await Task.sleep(for: .milliseconds(600))
        record("backmenu: a plain click still goes back exactly one page", name() == "Bravo", "at \(name())")
    }

    /// `backmenushots`: the sidebar's back menu open over a demo tab, Light then Dark
    static func stageBackMenuShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "backmenushots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let createFromArray = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray")
            .map { unsafeBitCast($0, to: CreateFromArray.self) }
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("backmenu shots: a window", false) }
        let (selected, collapsed, frame) = (manager.selectedTabID, manager.isSidebarCollapsed, window.frame)
        let tab = manager.newTab(url: nil, select: true)
        defer {
            HistoryMenu.shown?.cancelTracking()
            manager.close(tab)
            manager.selectedTabID = selected
            manager.isSidebarCollapsed = collapsed
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
        }
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 500).rounded(), y: (area.midY - 340).rounded(), width: 1000, height: 680), display: true)
        let folder = FileManager.default.temporaryDirectory.appending(path: "selftest-backmenushots-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, title) in ["Train Times", "Meeting Notes", "Design Board", "Roadmap", "Winter Recipes"].enumerated() {
            let page = folder.appending(path: "\(index).html")
            try? Data("""
                <html><title>\(title)</title><body style='font:15px -apple-system;margin:48px'><h1>\(title)</h1></body></html>
                """.utf8).write(to: page)
            tab.webView.loadFileURL(page, allowingReadAccessTo: folder)
            await settle(.seconds(5)) { tab.url == page && tab.title == title && !tab.isLoading }
        }
        func anchors(in view: NSView) -> [HistoryMenuAnchorView] {
            (view as? HistoryMenuAnchorView).map { [$0] } ?? view.subviews.flatMap(anchors)
        }
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(2))
            guard let button = window.contentView.map(anchors)?.first(where: { !$0.history.isForward && !$0.isHiddenOrHasHiddenAncestor })
            else { return record("backmenu shots: the back button is up", false) }
            // a run-loop block, not the main queue, so this task still runs while the menu tracks
            RunLoop.main.perform { MainActor.assumeIsolated { button.history.show() } }
            let pid = Int(getpid()), level = Int(CGWindowLevelForKey(.popUpMenuWindow))
            var menus: [Int] = []
            await settle(.seconds(5)) {
                menus = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                    .filter { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == level }
                    .compactMap { $0[kCGWindowNumber as String] as? Int }
                return !menus.isEmpty
            }
            try? await Task.sleep(for: .milliseconds(600))
            var ids = (menus + [window.windowNumber]).map { UnsafeRawPointer(bitPattern: $0) }
            let top = NSScreen.screens.first?.frame.maxY ?? 0, f = window.frame
            let image = CFArrayCreate(nil, &ids, ids.count, nil).flatMap {
                createFromArray?(CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height), $0, 1 << 3)?.takeRetainedValue()
            }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let path = out.appending(path: "backmenu-\(look).png")
            record("backmenu shots: \(path.path)", !menus.isEmpty && (try? png?.write(to: path)) != nil,
                "\(menus.count) menu windows")
            HistoryMenu.shown?.cancelTracking()
            try? await Task.sleep(for: .milliseconds(400))
        }
    }
}
#endif
