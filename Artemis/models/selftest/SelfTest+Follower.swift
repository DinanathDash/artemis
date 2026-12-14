// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    private static let followerPage = """
        <html><head><meta name=color-scheme content="light dark"></head><body style="font:15px -apple-system;padding:24px">
        <h2 id=title></h2><p><a id=next href="/read">Read on</a> · <a id=cmd href="/behind">Later</a> · <a id=jump href="#below">Jump</a></p>
        <p id=below style="margin-top:1600px">Below</p>
        <script>document.title = document.getElementById('title').textContent =
        location.pathname.slice(1).replace(/^./, c => c.toUpperCase())</script></body></html>
        """

    /// a linked split pane's plain link clicks load in its follower; every other click keeps its meaning
    static func testFollower(manager: TabManager) async {
        guard let served = serveLoopback(followerPage) else { return record("follower: a page to serve", false) }
        defer { close(served.socket) }
        let base = "http://127.0.0.1:\(served.port)"
        func page(_ path: String) -> URL { URL(string: base + path)! }
        let leader = manager.newTab(url: page("/results"), select: true)
        let follower = manager.newTab(url: page("/reading"), select: false)
        var opened: [BrowserTab] = []
        defer { (opened + [leader, follower]).forEach { manager.close($0) } }
        await settle(.seconds(8)) { !leader.isLoading && !follower.isLoading && leader.url != nil && follower.url != nil }
        guard let group = manager.createSplit([leader, follower], anchor: leader) else {
            return record("follower: a split forms", false)
        }
        manager.selectedTabID = leader.id
        func linkAction() -> CommandAction? {
            CommandBarEngine(manager: manager).items(input: "links", scope: .actions, textHits: [], suggestions: [])
                .compactMap { if case .action(let action) = $0.kind, action.id == "split-link" { action } else { nil } }.first
        }
        func click(_ id: String) async {
            _ = try? await leader.webView.evaluateJavaScript("document.getElementById('\(id)').click(); 1")
            try? await Task.sleep(for: .milliseconds(600))
        }

        let offer = linkAction()
        offer?.run()
        record(
            "follower: the command bar offers Open Links in Other Pane and links the focused pane to the other",
            offer?.title == "Open Links in Other Pane" && group.isLinked && group.linkSourceID == leader.id
                && group.linkTargetID == follower.id, offer?.title ?? "not offered")

        await click("next")
        await settle(.seconds(5)) { follower.url == page("/read") && !follower.isLoading }
        record(
            "follower: a plain link click in the leader loads in the follower, the leader keeping its page",
            follower.url == page("/read") && leader.url == page("/results"),
            "leader \(leader.url?.path() ?? "nil"), follower \(follower.url?.path() ?? "nil")")

        // a real press, so the held key reaches WebKit
        _ = try? await leader.webView.evaluateJavaScript(
            "document.getElementById('cmd').style.cssText = 'position:fixed;inset:0;z-index:9'; 1")
        SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
        manager.selectedTabID = leader.id
        await pressNatively(on: leader.webView, .command)
        await settle(.seconds(3)) { manager.currentSpace.tabs.contains { $0.lastAttemptedURL == page("/behind") } }
        opened = manager.currentSpace.tabs.filter { $0.lastAttemptedURL == page("/behind") }
        record(
            "follower: a ⌘-click in the leader still opens a background tab, the follower untouched",
            opened.count == 1 && follower.url == page("/read") && leader.url == page("/results")
                && manager.selectedTabID == leader.id, "\(opened.count) opened, follower \(follower.url?.path() ?? "nil")")
        _ = try? await leader.webView.evaluateJavaScript("document.getElementById('cmd').style.cssText = ''; 1")

        await click("jump")
        record(
            "follower: an in-page #anchor stays in the leader",
            leader.url?.fragment == "below" && follower.url == page("/read"),
            "leader \(leader.url?.absoluteString ?? "nil")")

        let mail = URL(string: "mailto:someone@example.com")!
        record("follower: a link to another app stays with the leader", !manager.routeLinkedNavigation(from: leader, to: mail))

        guard let blob = try? JSONEncoder().encode(manager.sessionSnapshot()),
            let back = try? JSONDecoder().decode(BrowsingSession.self, from: blob),
            let saved = back.spaces.first(where: { $0.id == manager.currentSpace.id })
        else { return record("follower: the session round-trips", false) }
        let restored = TabManager.makeSpace(from: saved).splitGroups.first { $0.id == group.id }
        record(
            "follower: a session save and restore keeps the leader and its follower",
            restored?.isLinked == true && restored?.linkSourceID == leader.id && restored?.linkTargetID == follower.id)

        let off = linkAction()
        off?.run()
        leader.load(page("/results"))
        await settle(.seconds(5)) { leader.url == page("/results") && !leader.isLoading }
        await click("next")
        await settle(.seconds(5)) { leader.url == page("/read") && !leader.isLoading }
        record(
            "follower: Unlink Panes ends it, and a plain click navigates the leader again",
            off?.title == "Unlink Panes" && !group.isLinked && leader.url == page("/read") && follower.url == page("/read"),
            "leader \(leader.url?.path() ?? "nil")")

        await testFollowerChoice(manager: manager, group: group, leader: leader, follower: follower, page: page)
    }

    /// with three panes the follower is the other pane focused last, from every place that links them
    private static func testFollowerChoice(
        manager: TabManager, group: SplitGroup, leader: BrowserTab, follower: BrowserTab, page: (String) -> URL
    ) async {
        let third = manager.newTab(url: page("/third"), select: false)
        defer { manager.close(third) }
        manager.addToSplit(group, tab: third)
        let ids = group.tabIDs
        guard ids.count == 3, let at = ids.firstIndex(of: leader.id) else {
            return record("follower: a third pane joins", false, "\(ids.count) panes")
        }
        // the pane focused last that isn't next in order, so order alone can't pass
        let next = ids[(at + 1) % 3], recent = ids.first { $0 != leader.id && $0 != next }!
        func focusRecentThenLeader() {
            manager.selectedTabID = recent
            manager.selectedTabID = leader.id
        }
        focusRecentThenLeader()
        manager.toggleSplitLinked(group)
        record(
            "follower: with three panes the follower is the other pane focused last, not the next in order",
            group.follower(of: leader.id) == recent && group.linkSourceID == leader.id && group.linkTargetID == recent)
        manager.clearSplitLink(group)

        focusRecentThenLeader()
        let sidebar = MenuEntryActions.actions(Sidebar.splitRowMenuEntries(group, in: manager))
            .first { $0.title == "Open Links in Other Pane" }
        sidebar?.perform()
        record(
            "follower: the sidebar's Open Links in Other Pane picks the same follower",
            sidebar != nil && group.linkSourceID == leader.id && group.linkTargetID == recent)
        manager.clearSplitLink(group)

        let menu = paneMenu(of: leader)
        let picker = menu?.items.first { $0.title == "Open Links In" }?.submenu
        let choice = picker?.items.firstIndex { $0.representedObject as? BrowserTab.ID == follower.id }
        if let picker, let choice { picker.performActionForItem(at: choice) }
        record(
            "follower: the page menu still links to the pane picked from Open Links In",
            choice != nil && group.linkSourceID == leader.id && group.linkTargetID == follower.id,
            "\(picker?.items.map(\.title) ?? [])")

        manager.setSplitLink(group, source: leader.id, target: follower.id)
        let unlink = paneMenu(of: leader)?.items.contains { $0.title == "Unlink Panes" } == true
        manager.close(follower)
        record(
            "follower: the page menu offers Unlink Panes, and closing the follower ends the link",
            unlink && manager.currentSpace.splitGroup(containing: leader.id)?.isLinked != true)
    }

    /// the page's context menu as a right-click in its middle builds it
    private static func paneMenu(of tab: BrowserTab) -> NSMenu? {
        let view = tab.webView
        guard let window = view.window,
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return nil }
        let menu = NSMenu()
        view.willOpenMenu(menu, with: event)
        return menu
    }

    /// the leader's badge and the page menu's link item, light and dark, in /private/tmp/artemis-perf/followershots
    static func stageFollowerShots(manager: TabManager) async {
        guard let served = serveLoopback(followerPage), let window = SelfTest.mainWindow() else {
            return record("follower shots: a page and a window", false)
        }
        defer { close(served.socket) }
        let folder = URL(filePath: "/private/tmp/artemis-perf/followershots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let leader = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/results"), select: true)
        let follower = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/reading"), select: false)
        let appearance = NSApp.appearance
        defer {
            NSApp.appearance = appearance
            [leader, follower].forEach { manager.close($0) }
        }
        await settle(.seconds(8)) { !leader.isLoading && !follower.isLoading && leader.url != nil && follower.url != nil }
        guard let group = manager.createSplit([leader, follower], anchor: leader) else {
            return record("follower shots: a split forms", false)
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        // on-screen windows inside the browser's frame, menus included: only this app's draw without screen access
        func shot(_ name: String) -> Bool {
            guard let screen = window.screen else { return false }
            let frame = window.frame
            let rect = CGRect(x: frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            let image = createImage?(rect, 1, 0, 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            return (try? png?.write(to: folder.appending(path: "\(name).png"))) != nil
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for (mode, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: mode)
            manager.clearSplitLink(group)
            manager.selectedTabID = leader.id
            try? await Task.sleep(for: .seconds(1.5))
            let menuPNG = folder.appending(path: "menu-\(name).png")
            try? FileManager.default.removeItem(at: menuPNG)
            if let menu = paneMenu(of: leader) {
                let view = leader.webView
                // the menu tracks in a nested run loop; the timer runs in its mode
                let timer = Timer(timeInterval: 1, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        _ = shot("menu-\(name)")
                        menu.cancelTracking()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                // in the view, popUp would run willOpenMenu again and double the items
                let spot = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                menu.popUp(positioning: nil, at: window.convertPoint(toScreen: spot), in: nil)
            }
            record(
                "follower shots: the page menu with Open Links in Other Pane (\(name))",
                FileManager.default.fileExists(atPath: menuPNG.path()))
            manager.setSplitLink(group, source: leader.id, target: follower.id)
            try? await Task.sleep(for: .seconds(1.5))
            record("follower shots: the leader's badge (\(name))", shot("badge-\(name)"))
        }
    }
}
#endif
