// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import UniformTypeIdentifiers
import WebKit

extension Addons {
    /// the easels plug-in, while it is added and loaded
    static var easels: EaselService? { AddonPlugins.shared.service(.easels) }
}

/// an easel's tab: a blank page at `artemis-easel://<id>` that the easels add-on's canvas covers
final class EaselPages: NSObject, WKURLSchemeHandler, EaselHost {
    static let shared = EaselPages()
    nonisolated static let scheme = "artemis-easel"
    /// the longest side, in pixels, the plug-in keeps a picture at
    static let maxSide = 4096
    private static let canvas = NSUserInterfaceItemIdentifier("easel-canvas")
    /// posted after an import, so lists of easels read the folder again
    static let imported = Notification.Name("EaselPages.imported")

    static func url(_ id: String) -> URL { URL(string: "\(scheme)://\(id)")! }

    static func id(of url: URL?) -> String? { url?.scheme == scheme ? url?.host() : nil }

    static func folder(of profile: Profile) -> URL { profile.file("Easels") }

    /// nil for an incognito page, which opens no easel
    private static func folder(of tab: BrowserTab) -> URL? {
        guard !tab.isPrivate else { return nil }
        return BrowserCore.shared.profile(ProfileStore.proxyProfile(of: tab.dataStore)).map { folder(of: $0) }
    }

    /// true when `action` may load an easel: the tab's own load, reload or history, never a page's link or frame
    static func allows(_ action: WKNavigationAction, in tab: BrowserTab) -> Bool {
        guard let url = action.request.url, url.scheme == scheme else { return true }
        return action.targetFrame?.isMainFrame == true
            && (url == tab.requestedURL || url == tab.webView.url || action.navigationType == .backForward)
    }

    /// puts the canvas over `tab` while it shows an easel, and takes it off once it doesn't
    func cover(_ tab: BrowserTab) {
        let page = tab.webView
        for old in page.subviews where old.identifier == Self.canvas { old.removeFromSuperview() }
        guard let id = Self.id(of: page.url), let folder = Self.folder(of: tab), let canvas = Addons.easels?.canvas(id, in: folder)
        else { return }
        canvas.identifier = Self.canvas
        canvas.frame = page.bounds
        canvas.autoresizingMask = [.width, .height]
        page.addSubview(canvas)
        if tab.manager?.selectedTab === tab { tab.webHost?.focusHostedWebView() }
    }

    /// the canvas over `tab`, while it shows an easel
    static func canvas(over tab: BrowserTab) -> NSView? { tab.webView.subviews.first { $0.identifier == canvas } }

    /// after the add-on comes or goes, in locked spaces too
    func reloadAll() {
        let core = BrowserCore.shared
        for tab in core.allEssentials + core.spaces.flatMap(\.tabs) where Self.id(of: tab.url) != nil { tab.webView.reload() }
    }

    /// what an Arc import's alert says under its headline: what was already here and every kind of thing left out,
    /// whole easels (phrases starting "easel") first
    static func summary(of result: EaselImport) -> String {
        let whole = { (phrase: String) in phrase.hasPrefix("easel") }
        let named = result.skipped.sorted { (whole($1.key) ? 1 : 0, $1.value, $0.key) < (whole($0.key) ? 1 : 0, $0.value, $1.key) }
        let shown = named.prefix(named.count > 20 ? 19 : 20).map { "• \($0.key): \($0.value)" }
        let rest = named.dropFirst(shown.count).reduce(0) { $0 + $1.value }
        return [
            result.stopped ? "Artemis stopped partway: this export unpacks to far more than its own size." : nil,
            result.already > 0 && !result.imported.isEmpty ? "\(result.already) \(result.already == 1 ? "was" : "were") already here." : nil,
            named.isEmpty ? nil : (["Left out:"] + shown + (rest > 0 ? ["• other things: \(rest)"] : [])).joined(separator: "\n"),
        ].compactMap { $0 }.joined(separator: "\n")
    }

    /// easels with a tab in, or archived from, a locked space: listed nowhere, opened or deleted only from inside it
    static func locked() -> Set<String> {
        let core = BrowserCore.shared
        let spaces = core.spaces.filter(SpaceLock.shared.isLocked)
        let open = spaces.flatMap(\.tabs).flatMap { [$0.url ?? $0.pendingURL ?? $0.lastAttemptedURL, $0.pinnedURL] }
        let archived = core.profiles.flatMap(\.archive.entries).filter(ArchiveStore.filed(by: spaces))
        return Set(open.compactMap { id(of: $0) } + archived.compactMap { id(of: $0.url) })
    }

    /// moves the easel to the Trash and closes its tabs
    func delete(_ id: String, in folder: URL) {
        guard !Self.locked().contains(id) else { return }
        Addons.easels?.delete(id, in: folder)
        for tab in Scripting.tabs(incognito: false) where [tab.url, tab.pinnedURL].contains(Self.url(id)) { tab.manager?.close(tab) }
    }

    func open(_ url: URL, from canvas: NSView, flags: NSEvent.ModifierFlags) {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab
        else { return }
        tab.onOpenLink?(url, LinkClick.route(flags) ?? .peek)
    }

    func isPrivate(_ source: Any?) -> Bool {
        guard let view = source as? NSView else { return false }
        return ((view as? WKWebView)?.navigationDelegate as? BrowserTab)?.isPrivate == true
            || BrowserWindows.shared.manager(for: view.window)?.kind == .incognito
    }

    /// one hidden page at a time, app-wide
    private var queue: Task<EaselSnapshot, Never>?

    func snapshot(_ live: EaselLiveSource, at url: URL, for canvas: NSView) async -> EaselSnapshot {
        guard ["http", "https"].contains(url.scheme?.lowercased()), !ProcessInfo.processInfo.isLowPowerModeEnabled,
            canvas.window?.occlusionState.contains(.visible) == true,
            let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab, let manager = tab.manager,
            manager.isShowing(tab), let space = Self.admitted(tab, in: manager)
        else { return .waiting }
        let previous = queue
        let task = Task {
            _ = await previous?.value
            guard Self.admitted(tab, in: manager) === space, manager.isShowing(tab), canvas.window?.occlusionState.contains(.visible) == true
            else { return EaselSnapshot.waiting }
            let shot = await PageSnapshot.picture(live, at: url, store: BrowserCore.shared.profile(of: space).dataStore)
            // the space may have locked while the page loaded
            return Self.admitted(tab, in: manager) === space ? shot : .waiting
        }
        queue = task
        return await task.value
    }

    /// one player per canvas, by the canvas
    private var players: [ObjectIdentifier: EaselPlayer] = [:]
    /// runs only while a player exists
    private var watch: Timer?

    func isVideo(_ url: URL) -> Bool { EaselPlayer.embed(for: url) != nil }

    func play(_ url: URL, in canvas: NSView, frame: CGRect) -> Bool {
        guard let embed = EaselPlayer.embed(for: url), canvas.window?.occlusionState.contains(.visible) == true,
            let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab, Self.id(of: tab.url) != nil,
            let manager = tab.manager, manager.isShowing(tab), let space = Self.admitted(tab, in: manager)
        else { return false }
        stopPlayer(in: canvas)
        let player = EaselPlayer(embed: embed, tab: tab, space: space)
        canvas.addSubview(player, positioned: .below, relativeTo: canvas.subviews.first)
        player.frame = frame
        players[ObjectIdentifier(canvas)] = player
        if watch == nil {
            // a hidden tab's page stays mounted and a relock leaves it in place, so its player is stopped from here
            let watch = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let pages = EaselPages.shared
                    for player in pages.players.values {
                        if let tab = player.tab, let manager = tab.manager, player.window?.occlusionState.contains(.visible) == true,
                            manager.isShowing(tab), Self.admitted(tab, in: manager) === player.space
                        {
                            continue
                        }
                        pages.stop(player)
                    }
                }
            }
            RunLoop.main.add(watch, forMode: .common)
            self.watch = watch
        }
        return true
    }

    /// a relock stops the player over `page` at once
    func locked(_ page: WKWebView) {
        for player in players.values where player.superview?.superview === page { stop(player) }
    }

    func movePlayer(in canvas: NSView, frame: CGRect) { players[ObjectIdentifier(canvas)]?.frame = frame }

    func stopPlayer(in canvas: NSView) {
        if let player = players[ObjectIdentifier(canvas)] { stop(player) }
    }

    func stop(_ player: EaselPlayer) {
        guard let key = players.first(where: { $0.value === player })?.key else { return }
        players[key] = nil
        player.pauseAllMediaPlayback(completionHandler: nil)
        player.stopLoading()
        player.navigationDelegate = nil
        player.uiDelegate = nil
        player.removeFromSuperview()
        if players.isEmpty {
            watch?.invalidate()
            watch = nil
        }
    }

    #if ARTEMIS_LAB
        func player(in canvas: NSView) -> EaselPlayer? { players[ObjectIdentifier(canvas)] }
    #endif

    /// the space whose profile pictures `tab`'s live captures; nil while private or locked
    static func admitted(_ tab: BrowserTab, in manager: TabManager) -> Space? {
        let space = manager.space(of: tab) ?? manager.currentSpace
        guard !tab.isPrivate, let profile = LiveSource.admittedProfile(of: space), profile == tab.profileID else { return nil }
        return space
    }

    func renamed(_ id: String, to name: String) {
        guard let title = try? JSONEncoder().encode(name) else { return }
        for tab in Scripting.tabs(incognito: false) where Self.id(of: tab.url) == id {
            tab.webView.evaluateJavaScript("document.title = \(String(decoding: title, as: UTF8.self))")
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'"]
        // only an easel's own tab learns anything of it
        let isPage = task.request.mainDocumentURL == url
        guard isPage else {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: headers)!)
            task.didReceive(Data())
            return task.didFinish()
        }
        let name = (webView.navigationDelegate as? BrowserTab).flatMap { Self.folder(of: $0) }.flatMap { folder in
            Addons.easels?.easels(in: folder).first { $0.id == Self.id(of: url) }?.name
        }
        let note = name != nil ? "" : Addons.easels == nil ? "Add Easels in Settings to open this easel." : "This easel isn't on this Mac."
        let title = (name ?? "Easel").replacing("&", with: "&amp;").replacing("<", with: "&lt;")
        let html =
            "<!doctype html><meta charset=utf-8><meta name=color-scheme content='light dark'><title>\(title)</title>"
            + "<body style='font:menu;display:grid;place-items:center;height:100vh;margin:0;opacity:.6'>\(note)"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(Data(html.utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

extension BrowserTab {
    var easelID: String? { EaselPages.id(of: url ?? pinnedURL) }
    /// the symbol a row shows for a tab with no site icon
    var glyph: String { easelID != nil ? "rectangle.3.group" : "globe" }
}

extension TabManager {
    /// a new easel as a pinned tab of the current space; offers the add-on when it isn't added
    func newEasel() {
        guard kind == .main, Addons.ID.offered.contains(.easels) else { return }
        guard Addons.shared.installed.contains(.easels) else { return card = .addon(.easels) }
        guard !asksToUnlock(), let easel = Addons.easels?.create(in: EaselPages.folder(of: currentProfile)) else { return }
        togglePin(newTab(url: EaselPages.url(easel.id), opensBar: false))
    }

    /// a web link dropped on an easel's row joins that easel; false for any other row
    func dropLink(_ url: URL, onRowOf tab: BrowserTab?) -> Bool {
        guard kind == .main, let id = tab?.easelID else { return false }
        return Addons.easels?.addLink(url, to: id, in: EaselPages.folder(of: currentProfile)) ?? false
    }

    /// asks for an Arc easels export, then brings it in; offers the add-on when it isn't added
    func chooseArcEasels() {
        guard Addons.ID.offered.contains(.easels), Addons.shared.arcEaselImport else { return }
        guard Addons.shared.installed.contains(.easels) else { return card = .addon(.easels) }
        let panel = FilePanel.open()
        panel.message = "Choose the ZIP that Arc's Export All Easels saved, or a folder from it."
        panel.allowedContentTypes = [.zip, .folder]
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importArcEasels(url) }
    }

    /// brings an Arc export's easels into this profile, then says what came in
    func importArcEasels(_ export: URL) async {
        guard Addons.shared.arcEaselImport, let service = Addons.easels else { return }
        let result = await service.importArc(export, into: EaselPages.folder(of: currentProfile))
        NotificationCenter.default.post(name: EaselPages.imported, object: nil)
        let alert = NSAlert()
        guard let result else {
            alert.messageText = "No Arc easels found."
            alert.informativeText = "Choose the ZIP that Arc's Export All Easels saved."
            alert.runModal()
            return
        }
        let count = result.imported.count
        alert.messageText =
            count == 0 ? (result.already > 0 ? "These easels are already here." : "Nothing came in from Arc.")
            : count == 1 ? "Imported “\(result.imported[0].name)” from Arc." : "Imported \(count) easels from Arc."
        alert.informativeText = EaselPages.summary(of: result)
        alert.runModal()
    }

    /// shows the easel `id`, in its tab when this space has one
    func openEasel(_ id: String) {
        guard !EaselPages.locked().contains(id), !asksToUnlock() else { return }
        let url = EaselPages.url(id)
        if let tab = currentSpace.tabs.first(where: { $0.url == url || $0.pinnedURL == url }) { return focus(tab) }
        newTab(url: url, opensBar: false)
    }
}
