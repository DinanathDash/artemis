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
    /// The on-device intelligence layer. Two halves worth separating: the
    /// *gating* — which must hold whether or not a model exists on this machine —
    /// and the *jobs*, which can only be checked where one does.
    /// runs a group of the Intelligence add-on's own tests, with the add-on added
    static func testIntelligencePlugin(_ group: String) async {
        await Addons.shared.install(.intelligence)
        guard let tests = Addons.intelligence as? IntelligenceSelfTests else {
            return record("\(group): the Intelligence add-on is loaded, with its tests", false)
        }
        await tests.selfTest(group, input: [:], record: { record($0, $1, $2) }, note: { note($0) })
    }

    static func testIntelligencePlugin(manager: TabManager) async {
        await Addons.shared.install(.intelligence)
        let defaults = UserDefaults.standard
        let switches = IntelligenceKeys.all.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(IntelligenceKeys.all, switches) { defaults.set(value, forKey: key) } }

        // this asserts the default, not the current value
        IntelligenceKeys.all.forEach(defaults.removeObject)
        record(
            "intelligence: every feature but naming sorted folders is off unless switched on",
            IntelligenceKeys.all.filter(defaults.bool) == [IntelligenceKeys.sortTabs])
        defaults.set(true, forKey: IntelligenceKeys.tidyTitles)
        record(
            "intelligence: a feature comes on alone",
            defaults.bool(forKey: IntelligenceKeys.tidyTitles) && !defaults.bool(forKey: IntelligenceKeys.askPage))
        defaults.set(true, forKey: IntelligenceKeys.askPage)

        note("intelligence: readiness — \(Addons.intelligence?.readinessNote ?? "no add-on")")

        // --- names ---------------------------------------------------------
        let store = TabNameStore.shared
        let url = URL(string: "https://names.selftest.example/page?utm_source=x#frag")!
        let sameePage = URL(string: "https://names.selftest.example/page")!
        store.setGenerated(nil, for: url)

        store.setGenerated("Model Name", for: url)
        record("names: a generated name is used", store.generated(for: url) == "Model Name")
        record(
            "names: tracking parameters don't mint a second name",
            store.generated(for: sameePage) == "Model Name")

        let typedTab = BrowserTab(restoring: url, pinned: false)
        typedTab.customName = "My Name"
        record("names: the name you typed wins", typedTab.displayTitle == "My Name")
        store.clearAllGenerated()
        record(
            "names: switching the feature off keeps the name you typed",
            typedTab.displayTitle == "My Name" && store.generated(for: url) == nil)

        // launch keeps the model's names only where tabs are
        let gone = URL(string: "https://names.selftest.example/gone")!
        store.setGenerated("Open", from: "Open Page", for: url)
        store.setGenerated("Gone", from: "Gone Page", for: gone)
        store.clearAllGenerated(keeping: [url])
        record(
            "names: the model's names for pages no tab is at are forgotten, with their titles",
            store.generated(for: url) == "Open" && store.generated(for: gone) == nil
                && store.generatedFrom(for: gone) == nil)
        store.setGenerated(nil, for: url)

        // clearing the field means "call it what the page calls itself", so it drops the
        // model's name too
        let renameTab = manager.newTab(url: nil, select: false)
        await load(renameTab, html: "<html><title>Page Title</title><body>x</body></html>")
        let renameURL = renameTab.url
        store.setGenerated("Model Name", from: "Page Title", for: renameURL)
        manager.rename(renameTab, to: "My Name")
        record("names: a typed name wins over the model's",
            renameTab.displayTitle == "My Name", renameTab.displayTitle)
        manager.rename(renameTab, to: "   ")
        record("names: emptying the field goes back to the page's own title",
            renameTab.displayTitle == "Page Title" && renameTab.customName == nil
                && store.generated(for: renameURL) == nil,
            renameTab.displayTitle)
        manager.close(renameTab)

        // a meaningful query is part of the page: two YouTube videos must not share a name
        let videoA = URL(string: "https://www.youtube.com/watch?v=aaaaaaaaaaa")!
        let videoB = URL(string: "https://www.youtube.com/watch?v=bbbbbbbbbbb")!
        store.setGenerated(nil, for: videoA)
        store.setGenerated(nil, for: videoB)
        store.setGenerated("Arc is dead", for: videoA)
        record("names: two videos on one path get separate names",
            store.generated(for: videoA) == "Arc is dead" && store.generated(for: videoB) == nil)
        // …but the player's own additions to that URL must not orphan the name
        let videoAPlaying = URL(
            string: "https://www.youtube.com/watch?v=aaaaaaaaaaa&pp=ygUDYXJj&t=42s")!
        record("names: playback parameters keep the same name",
            store.generated(for: videoAPlaying) == "Arc is dead",
            store.generated(for: videoAPlaying) ?? "nil")
        record("names: parameter order isn't identity",
            store.generated(for: URL(string: "https://www.youtube.com/watch?t=9&v=aaaaaaaaaaa")!)
                == "Arc is dead")
        store.setGenerated(nil, for: videoA)

        // a name made moments before quitting is flushed at terminate
        let persisted = URL(string: "https://persist.selftest.example/page")!
        store.setGenerated("Survives Quitting", for: persisted)
        store.saveNow()
        let onDisk = AppStorageLocation.loadDurable(
            [String: TabNameStore.Names].self,
            from: AppStorageLocation.file("tabnames.json"))
        record(
            "names: the model's name is on disk the moment the app is asked to quit",
            onDisk?[TabNameStore.key(persisted) ?? ""]?.generated == "Survives Quitting",
            onDisk?[TabNameStore.key(persisted) ?? ""]?.generated ?? "nil")
        store.setGenerated(nil, for: persisted)
        store.saveNow()

        // --- the jobs themselves --------------------------------------------
        guard Addons.intelligence?.isReady == true else {
            note("intelligence: no on-device model here, skipping the jobs")
            return
        }

        // the page's own words, not just its title: what a name is built from
        let contextTab = manager.newTab(url: nil, select: false)
        await load(
            contextTab,
            html: """
                <html><head><title>Pricing</title>
                <meta name="description" content="Plans for the Aurora time-tracking app">
                </head><body><nav>Home About</nav><h1>Aurora Plans</h1>
                <p>Team and solo plans for tracking billable hours.</p></body></html>
                """)
        let context = await PageText.summaryContext(from: contextTab.webView)
        record(
            "intelligence: page context carries the heading and description",
            context?.contains("Aurora Plans") == true
                && context?.contains("time-tracking") == true,
            context?.prefix(90).description ?? "nil")
        record(
            "intelligence: page context leaves out the navigation furniture",
            context?.contains("Home About") != true)

        // an unread badge is not a new page: YouTube, Gmail and Slack rewrite their title to
        // "(14) Real Title" and back as notifications arrive
        record(
            "names: an unread count isn't a different page",
            TabManager.normalisedTitle("(14) AFTER 15 YEARS, MOJANG HAS GIVEN US MATH.")
                == "AFTER 15 YEARS, MOJANG HAS GIVEN US MATH."
                && TabManager.normalisedTitle("(3) (7) Inbox") == "Inbox"
                && TabManager.normalisedTitle("Plain title") == "Plain title")

        // a question reads the page's main region, not the app chrome around it
        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        let chrome = String(repeating: "Inbox Drafts Sent Archive ", count: 30)
        let prose = String(repeating: "The kākāpō is a flightless parrot. ", count: 10)
        tab.webView.loadHTMLString(
            """
            <html><body><div role="toolbar">New Reply Forward Delete</div>
            <nav>\(chrome)</nav><main hidden>\(String(repeating: "Yesterday's stale view. ", count: 12))</main>
            <div role="main"><div role="menubar"><button>Flag</button></div>\(prose)
            <span style="display:none">Call 0800 123 456 today</span>
            <span style="font-size:0">Call 0800 font</span><span style="opacity:0">Call 0800 faded</span>
            <div style="max-height:0;overflow:hidden">Call 0800 clipped</div>
            <span style="position:absolute;left:-9999px">Call 0800 offscreen</span>
            <span style="visibility:hidden">Call 0800 invisible <b style="visibility:visible">Shown</b></span>
            <span style="visibility:hidden"><button>Call 0800 now</button></span>
            <span style="position:absolute;clip:rect(0 0 0 0)">Call 0800 cliprect</span>
            <span style="color:rgba(255,0,0,0)">Call 0800 transparent</span>
            <span style="position:absolute;top:-5000px">Call 0800 above</span>
            <div style="position:relative;height:0;padding-bottom:30%;overflow:hidden"><p>Aspect caption</p></div>
            <h2 style="background:linear-gradient(red,blue);-webkit-background-clip:text;color:transparent">Gradient heading</h2>
            <div style="opacity:0;transition:opacity 1s">Reveal later</div><li role="button" value="2">Two</li>
            <button value="8f3a2c">Buy now</button><a class="cta" href="#">Adopt a parrot</a></div>
            </body></html>
            """, baseURL: URL(string: "https://ask.selftest.example/"))
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading { break }
        }
        let focused = await PageText.focus(from: tab.webView)
        let whole = await PageText.extract(from: tab.webView) ?? ""
        let text = focused?.text ?? ""
        record(
            "page text: a question reads the main region without the chrome",
            text.hasPrefix("The kākāpō") && !text.contains("Inbox") && !text.contains("Flag")
                && whole.contains("Inbox"),
            String(text.prefix(80)))
        record(
            "page text: hidden text and a hidden <main> stay out",
            !text.contains("0800") && !text.contains("stale view") && text.contains("Shown")
                && text.contains("Aspect caption") && text.contains("Gradient heading")
                && text.contains("Reveal later"),
            String(text.suffix(120)))
        record(
            "page text: the region's buttons by label, without the toolbar's",
            focused?.actions == ["Two", "Buy now", "Adopt a parrot"], focused?.actions?.description ?? "nil")
        _ = try? await tab.webView.evaluateJavaScript("getSelection().selectAllChildren(document.querySelector('[role=main]'))")
        let selected = await PageText.focus(from: tab.webView)
        _ = try? await tab.webView.evaluateJavaScript("getSelection().removeAllRanges()")
        record(
            "page text: a selection is read with no buttons, so no ask comes from it",
            selected.map { $0.text.contains("kākāpō") && $0.actions == nil } == true,
            selected.map { "\($0.text.count) chars, actions \($0.actions?.description ?? "nil")" } ?? "nil")

        // the find bar's "search instead" lands the question in ⌘T as typed text
        let seed = "who is the current CEO of Twitter?"
        func showsSeed(_ view: NSView) -> Bool {
            (view as? NSTextField)?.stringValue == seed || view.subviews.contains(where: showsSeed)
        }
        manager.commandBarSeed = seed
        manager.openNewTabBar()
        var typed = false
        for _ in 0..<20 where !typed {
            try? await Task.sleep(for: .milliseconds(100))
            typed = NSApp.windows.contains { $0.contentView.map(showsSeed) ?? false }
        }
        record("command bar: a seeded question is typed into the bar", typed && manager.commandBarSeed == nil)
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(300))
        manager.editAddress()
        manager.commandBarSeed = seed
        try? await Task.sleep(for: .milliseconds(300))
        let ignored = manager.commandBarSeed == seed
        manager.isCommandBarVisible = false
        manager.addressBarOrigin = nil
        record(
            "command bar: the address bar leaves a seed alone, and closing drops it",
            ignored && manager.commandBarSeed == nil)

        await (Addons.intelligence as? IntelligenceSelfTests)?.selfTest(
            "intelligence", input: ["context": context ?? ""], record: { record($0, $1, $2) }, note: { note($0) })
        manager.close(contextTab)
    }
}
#endif
