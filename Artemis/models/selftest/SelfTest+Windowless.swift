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
    /// with every browser window closed the app stays up, and ⌘T and ⌘N each open a window. the
    /// suite's task ends with its window, so this runs in a task of its own
    static func testWindowless() async {
        reportedCancel = true
        await Task { @MainActor in
            await testPagesLeftOpen()
            @MainActor func closeAll() async {
                let windows = BrowserWindows.shared.allManagers.compactMap { BrowserWindows.shared.window(of: $0) }
                for window in windows { window.close() }
                await settle { BrowserWindows.shared.allManagers.isEmpty }
            }
            // the managers a close left registered, and whether each still has its window
            @MainActor func lingering() -> String {
                BrowserWindows.shared.allManagers.map { manager in
                    let shown = BrowserWindows.shared.window(of: manager)?.isVisible.description ?? "gone"
                    return "\(manager.kind)/\(shown)/\(manager.selectedTab?.lastAttemptedURL?.absoluteString ?? "-")"
                }.joined(separator: ",")
            }
            await closeAll()
            let closed = BrowserWindows.shared.allManagers.isEmpty
            let stayed = lingering()
            press("t")
            await settle(.seconds(15)) { BrowserWindows.shared.mainManagers.first?.isCommandBarVisible == true }
            let viaNewTab = BrowserWindows.shared.mainManagers.first
            record(
                "windowless: with every window closed, ⌘T opens a window on the new-tab bar",
                closed && viaNewTab?.isCommandBarVisible == true
                    && viaNewTab.flatMap { BrowserWindows.shared.window(of: $0) }?.isVisible == true,
                "closed \(closed) [\(stayed)] windows \(BrowserWindows.shared.mainManagers.count) "
                    + "bar \(viaNewTab?.isCommandBarVisible ?? false)")
            await closeAll()
            press("n")
            await settle(.seconds(15)) { !BrowserWindows.shared.mainManagers.isEmpty }
            record(
                "windowless: and ⌘N opens one too",
                BrowserWindows.shared.mainManagers.first.flatMap { BrowserWindows.shared.window(of: $0) }?.isVisible == true,
                "windows \(BrowserWindows.shared.mainManagers.count)")
            BrowserWindows.shared.mainManagers.first?.newTab(url: URL(string: "about:blank")!)
            await closeAll()
            // a bar raised after its window closed, as a late opener leaves it
            BrowserWindows.shared.seed?.isCommandBarVisible = true
            press("t")
            await settle(.seconds(15)) { BrowserWindows.shared.mainManagers.first?.isCommandBarVisible == true }
            let onPage = BrowserWindows.shared.mainManagers.first
            record(
                "windowless: ⌘T opens a window on the bar even when the closed one left it raised",
                onPage?.isCommandBarVisible == true
                    && onPage.flatMap { BrowserWindows.shared.window(of: $0) }?.isVisible == true,
                "windows \(BrowserWindows.shared.mainManagers.count) bar \(onPage?.isCommandBarVisible ?? false) "
                    + "blank \(onPage?.selectedTab?.isBlank ?? true)")
            await closeAll()
            let handled = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            await settle(.seconds(15)) { !BrowserWindows.shared.mainManagers.isEmpty }
            try? await Task.sleep(for: .seconds(2))
            record(
                "windowless: a Dock click with every window closed opens one window and leaves AppKit none to add",
                handled == false && BrowserWindows.shared.mainManagers.count == 1,
                "handled \(String(describing: handled)) windows \(BrowserWindows.shared.mainManagers.count)")

            // an extension from before the install sheet listed its scripts' sites, loaded with no window open
            await closeAll()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-sites-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest: [String: Any] = [
                "manifest_version": 3, "name": "Artemis Sites Probe", "version": "1.0",
                "content_scripts": [["matches": ["https://scripted.example/*"], "js": ["cs.js"]]],
            ]
            try? JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
            try? Data().write(to: folder.appendingPathComponent("cs.js"))
            if let ext = try? await ExtensionManager.shared.installFromDisk(folder) {
                let extensions = ExtensionManager.shared
                ext.scriptSitesAllowed = nil
                extensions.escalationAnswerForTesting = .deny
                extensions.escalationsAskedForTesting = 0
                extensions.askAboutScriptSites(ext)
                try? await Task.sleep(for: .seconds(1))
                let early = extensions.escalationsAskedForTesting
                press("n")
                await settle(.seconds(15)) { ext.scriptSitesAllowed != nil }
                extensions.escalationAnswerForTesting = nil
                record(
                    "windowless: the question about an extension's script sites waits for the first window",
                    early == 0 && extensions.escalationsAskedForTesting == 1 && ext.scriptSitesAllowed == false,
                    "asked \(early) then \(extensions.escalationsAskedForTesting), answer \(String(describing: ext.scriptSitesAllowed))")
                extensions.remove(ext)
            } else {
                record("windowless: the question about an extension's script sites waits for the first window", false, "no extension")
            }

            await closeAll()
            let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
            await settle { BrowserWindows.shared.manager(for: scoutWindow)?.selectedTab != nil }
            if let scout = BrowserWindows.shared.manager(for: scoutWindow), let held = scout.selectedTab {
                // a page committing before the Scout's own about:blank makes the tab ask for that again
                await held.settle()
                await load(held, html: "<p id=w>artemis</p>", at: "https://scout.selftest.example/")
                let select = "(w => w ? (getSelection().selectAllChildren(w), getSelection().toString()) : '')"
                    + "(document.getElementById('w'))"
                let picked = (try? await held.webView.evaluateJavaScript(select)) as? String ?? ""
                // a test engine, so the opened tab loads nothing off the machine
                let (engines, custom) = (scout.core.profiles.map(\.searchEngine), Bangs.custom)
                let bang = Bang(trigger: "scouttest", name: "Test", template: "https://search.selftest.example/?q={q}")
                Bangs.setCustom(custom + [bang])
                for profile in scout.core.profiles { profile.searchEngine = .bang("scouttest") }
                let want = URLInput.searchURL(for: "artemis")
                let seeded = BrowserWindows.shared.seed != nil
                _ = held.webView.perform(Selector(("searchSelection")))
                await settle(.seconds(15)) {
                    BrowserWindows.shared.mainManagers.contains { $0.allTabs.contains { $0.lastAttemptedURL == want } }
                }
                let left = (try? await held.webView.evaluateJavaScript("getSelection().toString()")) as? String ?? "nil"
                record(
                    "windowless: Search with… in a Scout with no browser window opens one on the results",
                    BrowserWindows.shared.mainManagers.contains { $0.allTabs.contains { $0.lastAttemptedURL == want } },
                    "seed \(seeded) picked \(picked) left \(left) windows \(BrowserWindows.shared.mainManagers.count) scout shows "
                        + "\(scout.selectedTab?.lastAttemptedURL?.absoluteString ?? "nil")")
                for (profile, engine) in zip(scout.core.profiles, engines) { profile.searchEngine = engine }
                Bangs.setCustom(custom)
            } else {
                record(
                    "windowless: Search with… in a Scout with no browser window opens one on the results", false, "no Scout")
            }
            scoutWindow.close()

            // a link a Scout hands to the browser while none is open, and while one is still registering
            await closeAll()
            let handing = ScoutWindow.open(URL(string: "about:blank")!)
            await settle { BrowserWindows.shared.manager(for: handing)?.selectedTab != nil }
            if let scout = BrowserWindows.shared.manager(for: handing), let held = scout.selectedTab {
                @MainActor func shown(_ url: URL) -> Bool {
                    BrowserWindows.shared.mainManagers.contains { $0.allTabs.contains { $0.lastAttemptedURL == url } }
                }
                let behind = URL(string: "https://behind.selftest.example/")!
                scout.openLink(behind, as: .backgroundTab, from: held)
                await settle(.seconds(10)) { shown(behind) }
                let openedBehind = shown(behind)
                let raised = BrowserWindows.shared.mainManagers.contains { $0.selectedTab?.lastAttemptedURL == behind }
                for manager in BrowserWindows.shared.mainManagers { BrowserWindows.shared.window(of: manager)?.close() }
                await settle { BrowserWindows.shared.mainManagers.isEmpty && BrowserWindows.shared.seed != nil }
                let front = URL(string: "https://front.selftest.example/")!
                let opening = BrowserWindows.shared.nextManager(startingOn: nil)
                scout.openLink(front, as: .foregroundTab, from: held)
                try? await Task.sleep(for: .milliseconds(500))
                BrowserWindows.shared.seed = opening
                _ = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
                await settle(.seconds(10)) { shown(front) }
                try? await Task.sleep(for: .milliseconds(500))
                let windows = BrowserWindows.shared.mainManagers.count
                record(
                    "windowless: a link a Scout opens in a tab lands in a browser window, opened or still registering",
                    openedBehind && !raised && shown(front) && windows == 1,
                    "behind \(openedBehind) raised \(raised) front \(shown(front)) windows \(windows)")
            } else {
                record("windowless: a link a Scout opens in a tab lands in a browser window, opened or still registering", false, "no Scout")
            }
            handing.close()

            // an intent run with every browser window closed opens one for its tab
            await closeAll()
            let intent = NewTabIntent()
            intent.space = SpaceEntity(Scripting.spaces(incognito: false)[0])
            let made = (try? await intent.perform()) != nil
            let opened = BrowserWindows.shared.mainManagers.count
            record(
                "windowless: an intent run with every browser window closed opens one for its tab",
                made && opened == 1, "made \(made) windows \(opened) [\(lingering())]")

            // Open URL into a locked space, every browser window closed, fails without opening one
            await closeAll()
            let vault = Scripting.spaces(incognito: false)[0]
            let (guarded, check) = (vault.requiresUnlock, OwnerUnlock.check)
            OwnerUnlock.check = { _ in false }
            vault.requiresUnlock = true
            let open = OpenURLIntent()
            open.url = URL(string: "https://locked.intents.selftest.example/")!
            open.space = SpaceEntity(vault)
            let refused = (try? await open.perform()) == nil
            try? await Task.sleep(for: .seconds(1))
            let stray = BrowserWindows.shared.mainManagers
            let shows = stray.first.map { $0.currentSpace === vault ? "the locked space" : "another space" } ?? "-"
            vault.requiresUnlock = guarded
            OwnerUnlock.check = check
            record(
                "windowless: Open URL into a locked space with no window open fails without opening one",
                refused && stray.isEmpty, "refused \(refused) windows \(stray.count) showing \(shows) [\(lingering())]")

            // ⌘N while a shared browser window is open creates a blank local-space window,
            // never duplicating Window 1's tabs or sharing its ⌘W closes
            await closeAll()
            press("n")
            await settle(.seconds(15)) { !BrowserWindows.shared.sharedMainManagers.isEmpty }
            if let main = BrowserWindows.shared.sharedMainManagers.first,
                let mainWindow = BrowserWindows.shared.window(of: main)
            {
                let tabA = main.newTab(url: URL(string: "about:blank")!, select: true)
                let tabB = main.newTab(url: URL(string: "about:blank")!, select: false)
                main.isCommandBarVisible = false
                let beforeIDs = main.currentSpace.tabs.map(\.id)
                let beforeClosed = main.closedTabs.count
                becomeKey(mainWindow)
                press("n")
                await settle(.seconds(15)) {
                    BrowserWindows.shared.mainManagers.contains { $0 !== main && $0.hasLocalSpace }
                }
                let blank = BrowserWindows.shared.mainManagers.first { $0 !== main && $0.hasLocalSpace }
                let blankWindow = blank.flatMap { BrowserWindows.shared.window(of: $0) }
                let openedOK = blank != nil
                    && blank?.kind == .main
                    && blank?.isSharedBrowser == false
                    && blank?.currentSpace.tabs.isEmpty == true
                    && blank?.isCommandBarVisible == true
                    && blank?.currentSpace.profileID == main.currentSpace.profileID
                    && blank.map { $0.dataStore(for: $0.currentSpace).isPersistent } == true
                    && BrowserWindows.shared.sharedMainManagers.count == 1
                    && main.currentSpace.tabs.map(\.id) == beforeIDs
                record(
                    "windowless: ⌘N over an open browser window opens an empty persistent local-space window",
                    openedOK,
                    "blank=\(blank != nil) local=\(blank?.hasLocalSpace ?? false) tabs=\(blank?.currentSpace.tabs.count ?? -1) "
                        + "bar=\(blank?.isCommandBarVisible ?? false) shared=\(BrowserWindows.shared.sharedMainManagers.count)")

                if let blank, let blankWindow {
                    let localTab = blank.newTab(url: URL(string: "https://blank-close.selftest.example/")!, select: true)
                    blank.isCommandBarVisible = false
                    becomeKey(blankWindow)
                    await settle { blankWindow.isKeyWindow }
                    if blankWindow.isKeyWindow { press("w") } else { blank.closeSelectedTab() }
                    await settle { blank.currentSpace.tabs.isEmpty }
                    let isolatedClose = blank.currentSpace.tabs.isEmpty
                        && blankWindow.isVisible
                        && main.currentSpace.tabs.map(\.id) == beforeIDs
                        && main.closedTabs.count == beforeClosed
                    let reopened = blank.reopenLastClosedTab()
                    let isolatedReopen = reopened != nil
                        && reopened !== localTab
                        && blank.currentSpace.tabs.contains { $0 === reopened }
                        && !main.currentSpace.tabs.contains { $0 === reopened }
                        && main.currentSpace.tabs.map(\.id) == beforeIDs
                        && main.closedTabs.count == beforeClosed
                    record(
                        "windowless: ⌘W and ⇧⌘T in the new window affect only that window, never Window 1",
                        isolatedClose && isolatedReopen,
                        "closeOK=\(isolatedClose) reopenOK=\(isolatedReopen) mainTabs=\(main.currentSpace.tabs.count)")

                    // ⌘L in BlankWindow (with Window 1 open, then with Window 1 closed) opens and refocuses its own bar
                    blank.isCommandBarVisible = false
                    main.isCommandBarVisible = false
                    becomeKey(blankWindow)
                    await settle { blankWindow.isKeyWindow }
                    press("l")
                    await settle { blank.isCommandBarVisible }
                    let openedBlankBar = blank.isCommandBarVisible
                    await settle { blankWindow.firstResponder is NSTextView }
                    let focusWhileOpen = blank.commandBarFocusRequest
                    press("l")
                    await settle { blank.commandBarFocusRequest > focusWhileOpen }
                    let refocusedBlankBar = blank.commandBarFocusRequest > focusWhileOpen
                    record(
                        "windowless: ⌘L in BlankWindow while Window 1 is open targets BlankWindow",
                        openedBlankBar && !main.isCommandBarVisible && refocusedBlankBar,
                        "blankBar=\(openedBlankBar) mainBar=\(main.isCommandBarVisible) refocused=\(refocusedBlankBar)")

                    main.close(tabB)
                    main.close(tabA)
                    mainWindow.close()
                    await settle { BrowserWindows.shared.sharedMainManagers.isEmpty && BrowserWindows.shared.seed === main }
                    becomeKey(blankWindow)
                    await settle { blankWindow.isKeyWindow }
                    blank.isCommandBarVisible = false
                    let navigateCount = NSApp.mainMenu?.items.filter { $0.title == "Navigate" && !$0.isHidden }.count ?? 0
                    let spacesCount = NSApp.mainMenu?.items.filter { $0.title == "Spaces" && !$0.isHidden }.count ?? 0
                    let fileOpenLocCount = (NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu?.items.filter { $0.title == "Open Location…" && !$0.isHidden }.count) ?? 0
                    let editPasteCount = (NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu?.items.filter { $0.title == "Paste and Match Style" && !$0.isHidden }.count) ?? 0
                    let viewZoomCount = (NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu?.items.filter { $0.title == "Zoom In" && !$0.isHidden }.count) ?? 0
                    let aboutCount = (NSApp.mainMenu?.items.first?.submenu?.items.filter { $0.title == "About Artemis" && !$0.isHidden }.count) ?? 0
                    press("l")
                    await settle { blank.isCommandBarVisible }
                    let openedAlone = blank.isCommandBarVisible
                    let focusAlone = blank.commandBarFocusRequest
                    press("l")
                    await settle { blank.commandBarFocusRequest > focusAlone }
                    let refocusedAlone = blank.commandBarFocusRequest > focusAlone
                    record(
                        "windowless: ⌘L opens and refocuses the address bar in BlankWindow with Window 1 closed",
                        navigateCount == 1 && spacesCount == 1 && fileOpenLocCount == 1 && editPasteCount == 1 && viewZoomCount == 1 && aboutCount == 1 && openedAlone && refocusedAlone,
                        "navVis=\(navigateCount) spVis=\(spacesCount) openLoc=\(fileOpenLocCount) paste=\(editPasteCount) zoom=\(viewZoomCount) about=\(aboutCount) open=\(openedAlone) refocus=\(refocusedAlone)")

                    let reopenWhileBlank = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
                    blankWindow.close()
                    await settle { BrowserWindows.shared.allManagers.isEmpty }
                    record(
                        "windowless: closing Window 1 keeps it as seed while BlankWindow is open, and closing BlankWindow does not overwrite seed",
                        reopenWhileBlank == true && BrowserWindows.shared.seed === main,
                        "reopen=\(String(describing: reopenWhileBlank)) seedSame=\(BrowserWindows.shared.seed === main)")
                } else {
                    main.close(tabB)
                    main.close(tabA)
                    record("windowless: ⌘W and ⇧⌘T in the new window affect only that window, never Window 1", false, "no blank window")
                    record("windowless: closing Window 1 keeps it as seed while BlankWindow is open, and closing BlankWindow does not overwrite seed", false, "no blank window")
                }
            } else {
                record("windowless: ⌘N over an open browser window opens an empty persistent local-space window", false, "no main window")
            }

            // last in the group: menus drawn while the seed is out keep that manager until a real window opens
            await closeAll()
            let parked = BrowserWindows.shared.seed != nil
            // a window's root view takes the seed a moment before its window registers
            let opening = BrowserWindows.shared.nextManager(startingOn: nil)
            let counted = BrowserWindows.shared.hasMainWindow
            let left = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            try? await Task.sleep(for: .seconds(1))
            record(
                "windowless: a window that has taken the seed and not yet registered counts, so a reopen adds none",
                parked && counted && left == true && BrowserWindows.shared.allManagers.isEmpty,
                "parked \(parked) counted \(counted) left \(String(describing: left)) "
                    + "windows \(BrowserWindows.shared.allManagers.count) [\(lingering())]")
            BrowserWindows.shared.seed = opening
            _ = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            await settle(.seconds(15)) { !BrowserWindows.shared.mainManagers.isEmpty }
        }.value
    }

    /// the last browser window's close puts its own tabs to sleep, never a page another window still shows
    private static func testPagesLeftOpen() async {
        let windows = BrowserWindows.shared, scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
        let incognito = await Scripting.openWindow(incognito: true)
        await settle { windows.manager(for: scoutWindow)?.selectedTab != nil }
        guard let main = windows.mainManagers.first, let scout = windows.manager(for: scoutWindow)?.selectedTab, let incognito else {
            return record("windowless: a browser, a Scout and an incognito window open", false)
        }
        await scout.settle()
        let hidden = incognito.newTab(url: nil, select: true), behind = main.newTab(url: nil, select: true)
        let shown = [("Scout", scout), ("incognito", hidden)]
        for (name, tab) in shown + [("browser", behind)] {
            let html = "<p>\(name)</p><script>window.kept = '\(name)'</script>"
            await load(tab, html: html, at: "https://\(name.lowercased()).open.selftest.example/")
        }
        let ready = shown.allSatisfy { $0.1.canHibernate } && behind.canHibernate
        for manager in windows.mainManagers { windows.window(of: manager)?.close() }
        await settle(.seconds(15)) { behind.isHibernated }
        try? await Task.sleep(for: .seconds(3))
        for (name, tab) in shown {
            let kept = (try? await tab.webView.evaluateJavaScript("window.kept")) as? String
            record(
                "windowless: closing the last browser window leaves the page on screen in another window as it was (\(name))",
                ready && behind.isHibernated && !tab.isHibernated && kept == name,
                "ready \(ready), browser tab asleep \(behind.isHibernated), page asleep \(tab.isHibernated), holds \(kept ?? "nothing")")
        }
        scoutWindow.close()
        windows.window(of: incognito)?.close()
        windows.seed?.close(behind, files: false)
    }

    /// take a run's own visits back out of the user's history and archive: the
    /// reserved test names (RFC 2606), which a test host must use; a `.local` name
    /// resolves over multicast DNS and raises the Local Network prompt
    static func forgetTestTraces(_ manager: TabManager) {
        func isTestHost(_ url: URL) -> Bool {
            guard let host = url.host()?.lowercased() else { return false }
            let names = ["example", "test", "invalid", "example.com", "example.net", "example.org"]
            return names.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        for profile in manager.profiles {
            profile.history.forget { isTestHost($0.url) }
            profile.archive.forget { isTestHost($0.url) }
            profile.inputHistory.forget { URL(string: $0).map(isTestHost) ?? false }
            profile.history.saveNow()
            profile.archive.saveNow()
        }
    }

    // MARK: - Storage
}
#endif
