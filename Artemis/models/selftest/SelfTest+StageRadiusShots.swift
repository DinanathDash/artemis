// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// `radiishots`: the nested and floating shapes whose corners follow the radius rule, each imaged in light
    /// and dark from the lab's own windows into `ARTEMIS_BENCH_DIR/radiishots`; the overlay at 1x as well
    static func stageRadiusShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "radiishots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        guard let window = BrowserWindows.shared.window(of: manager), let screen = window.screen ?? NSScreen.main else {
            return record("radius shots: a browser window", false)
        }
        let defaults = UserDefaults.standard
        let keys = [WindowChrome.edgeInsetKey, "agentPanelWidth", AgentTask.enabledKey, SettingsView.paneKey]
        let (saved, frame, collapsed) = (keys.map { defaults.object(forKey: $0) }, window.frame, manager.isSidebarCollapsed)
        let page = manager.newTab(url: nil, select: true, opensBar: false)
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            manager.close(page)
            window.setFrame(frame, display: true)
            manager.isSidebarCollapsed = collapsed
            NSApp.appearance = nil
        }
        page.webView.loadHTMLString(
            "<title>Winter stock</title><body style='font:16px -apple-system;padding:40px'><h1>Winter stock</h1><p>Forty jars counted on Sunday.</p>",
            baseURL: URL(string: "https://radii.test/"))
        let area = screen.visibleFrame
        window.setFrame(NSRect(x: (area.midX - 508).rounded(), y: (area.midY - 320).rounded(), width: 1016, height: 641), display: true)
        manager.isSidebarCollapsed = false
        await settle(.seconds(10)) { !page.isLoading }

        func front(_ target: NSWindow) async {
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            target.makeKeyAndOrderFront(nil)
            await settle(.seconds(20)) { NSApp.isActive }
        }
        func shoot(_ name: String, _ target: NSWindow = window, nominal: Bool = false, staged: () -> Bool) async {
            var written: [String] = []
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try? await Task.sleep(for: .seconds(1))
                for scale in nominal ? [1, 2] : [2] {
                    let image = createImage?(.null, 1 << 3, CGWindowID(target.windowNumber), 1 | (scale == 1 ? 1 << 4 : 1 << 3))?
                        .takeRetainedValue()
                    let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                    let file = "\(name)-\(dark ? "dark" : "light")\(nominal ? "@\(scale)x" : "").png"
                    if (try? png?.write(to: out.appending(path: file))) != nil { written.append(file) }
                }
            }
            let ready = staged()
            NSApp.appearance = nil
            record("radius shots: \(name) is staged and imaged", ready && written.count == (nominal ? 4 : 2), "\(written)")
        }

        // a folded folder's peek, its last row under the pointer
        let titles = ["Pantry list", "Shelf labels", "Spice rack"]
        let tabs = titles.map { title in
            let tab = manager.newTab(url: nil, select: false, opensBar: false)
            tab.webView.loadHTMLString("<title>\(title)</title><body></body>", baseURL: URL(string: "https://radii.test/"))
            return tab
        }
        await settle(.seconds(10)) { tabs.allSatisfy { !$0.isLoading } }
        if let folder = manager.newFolder(with: tabs) {
            manager.rename(folder, to: "Recipes")
            manager.setExpanded(folder, false)
            await front(window)
            try? await Task.sleep(for: .milliseconds(600))
            let hand = DemoHand(at: CGPoint(x: window.frame.midX, y: window.frame.midY))
            if let row = DemoHand.frame(of: "Recipes", prefix: true) {
                await hand.move(to: CGPoint(x: row.midX, y: row.midY))
                await settle(.seconds(3)) { manager.isFolderPeekOpen }
                if let last = DemoHand.frame(of: titles[2], prefix: true) { await hand.move(to: CGPoint(x: last.midX, y: last.midY)) }
            }
            await shoot("folderpeek") { manager.isFolderPeekOpen }
            for tab in tabs { manager.close(tab) }
            manager.closeFolder(folder)
        } else {
            record("radius shots: a folder of three tabs", false)
        }

        // the collapsed sidebar out over the page, flush and at a rim
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView> ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        for rim in [0.0, 10] {
            defaults.set(rim, forKey: WindowChrome.edgeInsetKey)
            await front(window)
            manager.isSidebarCollapsed = true
            try? await Task.sleep(for: .milliseconds(700))
            manager.sidebarPeekRequest += 1
            let host = window.contentView.flatMap(sidebarHost)
            await settle { host.map { $0.frame.minX > -$0.frame.width / 2 } ?? false }
            await shoot("overlay-rim\(Int(rim))", nominal: true) { host.map { $0.frame.minX > -$0.frame.width / 2 } ?? false }
            manager.isSidebarCollapsed = false
            try? await Task.sleep(for: .milliseconds(700))
        }
        defaults.set(saved[0], forKey: WindowChrome.edgeInsetKey)

        // the agent asking, in its narrowest panel
        defaults.set(300.0, forKey: "agentPanelWidth")
        defaults.set(true, forKey: AgentTask.enabledKey)
        await front(window)
        let chat = AgentChat(
            id: UUID(), name: "Pantry stock", space: manager.currentSpace.id, updated: Date(),
            entries: [
                .init(kind: .user, text: "Count the jars on this page and mark the list as counted."),
                .init(kind: .agent, text: "Forty jars. To mark the list I need to press its button."),
            ])
        manager.openAgentChat(chat)
        let task = manager.agentTask
        let asking = Task { _ = await task?.ask("Click button \"Mark as counted\"", "radii.test", always: true) }
        await settle(.seconds(5)) { !(task?.questions.isEmpty ?? true) }
        await shoot("agent-ask") { manager.isAgentPanelVisible && !(task?.questions.isEmpty ?? true) }
        task?.questions.forEach { task?.answer($0, .refuse) }
        await asking.value
        manager.endAgent()
        AgentChats.shared.delete(chat.id, in: BrowserCore.shared.profile(of: manager.currentSpace))

        // Capture to Easel's sheet over the page
        await front(window)
        manager.easelCaptureDraft = EaselCaptureDraft(tab: page, space: manager.currentSpace)
        await shoot("easel-capture") { manager.easelCaptureDraft != nil }
        manager.endEaselCapture()

        // the onboarding's sidebar card and its window sketch
        Onboarding.labStep = 2
        Onboarding.replay.target = manager
        await front(window)
        await settle(.seconds(10)) { DemoHand.frame(of: "Continue") != nil }
        await shoot("onboarding-sketch") { DemoHand.frame(of: "Continue") != nil }
        Onboarding.labStep = nil
        Onboarding.replay.target = nil
        try? await Task.sleep(for: .milliseconds(700))

        // Settings' app icon picker
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        SettingsView.open(.appearance)
        await settle(.seconds(10)) { settings()?.title == SettingsPane.appearance.rawValue }
        if let pane = settings() {
            await front(pane)
            await shoot("app-icons", pane) { settings()?.title == SettingsPane.appearance.rawValue }
            pane.close()
        } else {
            record("radius shots: Settings opens on Appearance", false)
        }
    }
}
#endif
