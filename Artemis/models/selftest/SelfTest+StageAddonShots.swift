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
    /// `addonshots`: each add-on in use on artemisbrowser.app, imaged from the lab's own windows to
    /// artemis-perf/addonshots/<id>.png; "pane-" shots are for checking only
    static func stageAddonShots(manager: TabManager) async {
        let files = FileManager.default, defaults = UserDefaults.standard
        let tokens = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "addonshots")
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("addon shots: a browser window", false) }
        try? files.createDirectory(at: tokens, withIntermediateDirectories: true)
        let keys = [AgentTask.enabledKey, IntelligenceKeys.askPage, IntelligenceKeys.engine(IntelligenceKeys.askPage)]
        let (was, engines, catalogue, home) = (keys.map { defaults.object(forKey: $0) }, IntelligenceEngine.all, Addons.catalogueURL, manager.currentSpace)
        let space = manager.createSpace(
            name: "Artemis", icon: "moon.stars.fill", appearance: SpacePreset.all[0].appearance, profileID: manager.currentProfile.id)
        defer {
            for (key, value) in zip(keys, was) { defaults.set(value, forKey: key) }
            (IntelligenceEngine.all, Addons.catalogueURL) = (engines, catalogue)
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
            NSApp.appearance = nil
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        // the store's add-ons come from inside the lab, never the network
        Addons.catalogueURL = URL(string: "http://127.0.0.1:9/catalogue.json")
        let tabs = await openDemoSite(manager)
        manager.isCommandBarVisible = false
        let (page, notes) = (tabs[0], tabs[1])
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 508).rounded(), y: (area.midY - 320).rounded(), width: 1016, height: 641), display: true)
        // inside the rounded corners: window content only
        let rect = window.frame.insetBy(dx: 8, dy: 8)
        func front(_ tab: BrowserTab) async {
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
            await settle(.seconds(20)) { NSApp.isActive }
        }
        func shot(_ name: String, _ ready: Bool, of rect: NSRect = rect) async {
            try? await Task.sleep(for: .seconds(2))
            // an app behind another draws its windows dimmed
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
                await settle(.seconds(20)) { NSApp.isActive }
                try? await Task.sleep(for: .milliseconds(500))
            }
            let image = imageOwnWindows(in: rect), active = NSApp.isActive
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let written = (try? png?.write(to: tokens.appending(path: "\(name).png"))) != nil
            record(
                "addon shots: \(name) is staged and imaged in front", ready && active && written,
                "staged \(ready), in front \(active), \(image?.width ?? 0) × \(image?.height ?? 0) px, written \(written)")
        }
        func shot(_ id: Addons.ID, _ ready: Bool, of rect: NSRect = rect) async { await shot(id.rawValue, ready, of: rect) }

        await front(notes)
        let app = WebApps.shared.install(URL(string: "https://\(demoSite)/")!, name: "Artemis", from: space, icon: nil)
        ScoutWindow.open(app)
        let appWindow = WebApps.shared.window(of: app)
        func appPage() -> BrowserTab? { BrowserWindows.shared.manager(for: appWindow)?.selectedTab }
        await settle(.seconds(20)) { appPage()?.url?.host() == demoSite && appPage()?.isLoading == false }
        BrowserWindows.shared.manager(for: appWindow)?.card = nil
        appWindow?.setFrame(NSRect(x: rect.maxX - 668, y: rect.minY + 28, width: 640, height: 480), display: true)
        appWindow?.makeKeyAndOrderFront(nil)
        await shot(.webApps, appPage()?.url?.host() == demoSite && appPage()?.isLoading == false)
        WebApps.shared.remove(app)

        await front(page)
        await Addons.shared.install(.devTools)
        let toggle = AddonPlugins.shared.commands.first { $0.owner == .devTools }?.command.run
        toggle?(page.webView)
        try? await Task.sleep(for: .seconds(3))
        await shot(.devTools, toggle != nil)
        toggle?(page.webView)
        Addons.shared.uninstall(.devTools)

        await front(page)
        let summary = "Artemis is a free sidebar browser for the Mac, with spaces, Peek and split view, and ads blocked from the first page. "
            + "It rebuilds an Arc sidebar with its spaces, pinned tabs, folders and history, before Arc stops working on 22 December."
        let reply = try? JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": #"{"summary": "\#(summary)", "action": "none"}"#]]]
        ])
        if let served = serveLoopback(String(decoding: reply ?? Data(), as: UTF8.self), type: "application/json") {
            let engine = IntelligenceEngine(
                name: "Demo", baseURL: URL(string: "http://127.0.0.1:\(served.port)/v1")!, model: "demo", wordBudget: 1500)
            IntelligenceEngine.all = [engine]
            defaults.set(true, forKey: IntelligenceKeys.askPage)
            defaults.set(engine.id.uuidString, forKey: IntelligenceKeys.engine(IntelligenceKeys.askPage))
            manager.opensFindBarAsking = true
            manager.isFindBarVisible = true
            await settle { window.firstResponder is NSTextView }
            let field = window.firstResponder as? NSTextView
            field?.insertText("Summarise this page", replacementRange: NSRange(location: NSNotFound, length: 0))
            field?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try? await Task.sleep(for: .seconds(3))
            await shot(.intelligence, field != nil)
            manager.isFindBarVisible = false
            manager.opensFindBarAsking = false
            close(served.socket)
        }

        await front(page)
        defaults.set(true, forKey: AgentTask.enabledKey)
        let chat = AgentChat(
            id: UUID(), name: "What's new in Artemis", space: space.id, updated: Date(),
            entries: [
                .init(kind: .user, text: "What changed in the latest Artemis release? Put the short version here."),
                .init(kind: .step, text: "Read \(demoSite)", act: "take_snapshot"),
                .init(kind: .step, text: "Opened github.com/artemisbrowser/artemis/releases", act: "open_tab"),
                .init(kind: .agent, text: "The notes are on GitHub. To read all of **1.1** I need to open its full entry."),
            ])
        manager.openAgentChat(chat)
        let task = manager.agentTask
        let asking = Task { _ = await task?.ask("Click link \"Artemis 1.1\"", "github.com/artemisbrowser/artemis/releases", always: true) }
        await shot(.agent, task != nil && manager.isAgentPanelVisible)
        task?.questions.forEach { task?.answer($0, .refuse) }
        await asking.value
        manager.endAgent()
        AgentChats.shared.delete(chat.id, in: BrowserCore.shared.profile(of: space))

        await front(page)
        await Addons.shared.install(.boosts)
        if var boost = BoostStore.shared.create(host: demoSite) {
            boost.style = BoostStyle(tint: 175, tintAmount: 0.6, dark: true, font: "ui-serif")
            BoostStore.shared.update(boost)
        }
        page.webView.reload()
        try? await Task.sleep(for: .milliseconds(500))
        await settle(.seconds(20)) { !page.isLoading }
        manager.boostPane = .style
        manager.toggleBoostPanel()
        await shot(.boosts, manager.isBoostPanelVisible)
        manager.isBoostPanelVisible = false
        BoostStore.shared.boosts.filter { $0.host == demoSite }.forEach(BoostStore.shared.remove)
        Addons.shared.uninstall(.boosts)

        await front(page)
        if let capture: CaptureSelfTests = AddonPlugins.shared.service(.capture) {
            await capture.stageShots(of: page.webView, in: rect, folder: tokens, lab: CaptureLabHost(manager)) { await shot($0, $1, of: $2) }
        } else {
            record("addon shots: the Capture add-on is loaded", false)
        }

        let pictures = await easelDemoPictures(manager, page: page, notes: notes)
        let hadEasels = Addons.added.contains(.easels)
        await Addons.shared.install(.easels)
        let folder = EaselPages.folder(of: manager.currentProfile)
        if let tests: EaselSelfTests = AddonPlugins.shared.service(.easels), let id = tests.stageDemo(in: folder, pictures: pictures) {
            let tab = manager.newTab(url: EaselPages.url(id), opensBar: false)
            manager.togglePin(tab)
            await front(tab)
            await settle(.seconds(10)) { EaselPages.canvas(over: tab) != nil }
            await shot(.easels, pictures.count == 2 && EaselPages.canvas(over: tab) != nil)
            manager.togglePin(tab)
            manager.close(tab)
            try? files.removeItem(at: folder.appending(path: id))
        } else {
            record("addon shots: the Easels add-on is loaded", false)
        }
        if !hadEasels { Addons.shared.uninstall(.easels) }

        // the store itself, for checking: "pane-" shots stay out of the asset catalogue
        SettingsView.open(.addons)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        await settle(.seconds(10)) { labelled("About \(Addons.ID.devTools.title)") != nil }
        if let pane = settings() {
            pane.setFrame(NSRect(origin: pane.frame.origin, size: NSSize(width: pane.frame.width, height: 760)), display: true)
            await shot("pane-store", true, of: pane.frame)
            let opened = await tapLabelled("About \(Addons.ID.devTools.title)")
            await settle(.seconds(5)) { pane.attachedSheet != nil }
            await shot("pane-detail", opened && pane.attachedSheet != nil, of: pane.frame)
            _ = await tapLabelled("Done", in: pane.attachedSheet)
            SettingsSpotlight.shared.reveal(.capturesPresets)
            await settle(.seconds(10)) { labelled("New Preset", in: pane) != nil }
            await shot("pane-capture-settings", labelled("New Preset", in: pane) != nil, of: pane.frame)
            SettingsSpotlight.shared.lit = nil
            pane.close()
        }
    }
}
#endif
