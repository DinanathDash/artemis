// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import SwiftUI
import WebKit

enum SortTabs {
    /// the model's half of a sort, a folder's name; a self-test swaps in a fixed answer
    static var namer: (_ shares: [String], _ titles: [String]) async -> String? = { shares, titles in
        guard Addons.canRun(IntelligenceKeys.sortTabs),
            let model = Addons.intelligence, !titles.contains(where: { model.looksLikeInjection(title: $0, context: nil) })
        else { return nil }
        return await model.folderName(shares: shares, titles: titles)
    }

    /// characters of a page's own words a tab is grouped on
    private static let aboutLimit = 300

    private static let aboutScript = """
        (() => {
          const meta = document.querySelector('meta[property="og:description"], meta[name="description"]');
          const h1 = document.querySelector('h1');
          const skip = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','SVG','IFRAME','CANVAS']);
          const parts = [];
          let length = 0;
          const walk = (node) => {
            for (const child of node.childNodes) {
              if (length > \(aboutLimit)) return;
              if (child.nodeType === 3) { parts.push(child.nodeValue); length += child.nodeValue.trim().length; }
              else if (child.nodeType === 1 && !skip.has(child.tagName)) walk(child);
            }
          };
          if (document.body) walk(document.body);
          return [meta ? meta.getAttribute('content') || '' : '', h1 ? h1.textContent : '', parts.join(' ')]
            .map((text) => text.replace(/\\s+/g, ' ').trim().slice(0, \(aboutLimit))).filter(Boolean).join('. ');
        })()
        """

    /// `tabs` as the grouper reads them. a page's own words come from its live view, else from
    /// `index`; `readsPages` false keeps to titles and addresses
    static func items(_ tabs: [BrowserTab], index: FullTextIndex?, readsPages: Bool) async -> [SortItem] {
        var items = tabs.map { tab -> SortItem in
            let url = page(of: tab)
            var host = url?.host() ?? ""
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return SortItem(
                title: tab.displayTitle, host: host, site: PasswordStore.registrableDomain(host) ?? host,
                path: url.map { "\($0.path()) \($0.query() ?? "") \(SortGrouping.countries(inPath: $0.path()))" } ?? "")
        }
        guard readsPages else { return items }
        await withTaskGroup(of: (Int, String?).self) { group in
            for (offset, tab) in tabs.enumerated() where !tab.isPrivate {
                guard let url = page(of: tab) else { continue }
                group.addTask { @MainActor in
                    if let view = tab.madeWebView, view.url == url {
                        return (offset, (try? await view.evaluateJavaScript(aboutScript)) as? String)
                    }
                    return (offset, await index?.lead(of: url, limit: aboutLimit))
                }
            }
            for await (offset, about) in group { items[offset].about = about ?? "" }
        }
        return items
    }

    /// the model's name for a folder when it holds one of the folder's two leading words and no site's name
    static func accepted(_ name: String?, shares: [String], hosts: [String]) -> String? {
        guard var name = name?.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"'.:"))) else { return nil }
        if name == name.uppercased() { name = name.capitalized }
        func plain(_ text: String) -> String { text.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
        let words = plain(name).split(separator: " ")
        let brands = Set(hosts.flatMap { $0.split(separator: ".").dropLast() }.map { String($0) })
        guard (1...4).contains(words.count), name.count <= 32,
            shares.prefix(2).contains(where: { plain(name).contains(plain($0)) }),
            !words.contains(where: { brands.contains(String($0)) })
        else { return nil }
        return name
    }

    /// Today's top-level tabs that have a page, outside any split
    static func loose(in space: Space) -> [BrowserTab] {
        space.todayEntries.compactMap { entry in
            guard case .tab(let id) = entry, space.splitGroup(containing: id) == nil,
                let tab = space.tabs.first(where: { $0.id == id }), page(of: tab) != nil
            else { return nil }
            return tab
        }
    }

    /// every tab but one per address, fragments ignored: `preferred` stays, else the most recently used
    static func duplicates(in tabs: [BrowserTab], preferring preferred: BrowserTab.ID?) -> [BrowserTab] {
        var keepers: [String: BrowserTab] = [:]
        for tab in tabs {
            guard let key = address(tab) else { continue }
            guard let kept = keepers[key] else {
                keepers[key] = tab
                continue
            }
            if kept.id != preferred, tab.id == preferred || tab.lastAccessed > kept.lastAccessed { keepers[key] = tab }
        }
        return tabs.filter { tab in address(tab).map { keepers[$0] !== tab } ?? false }
    }

    private static func page(of tab: BrowserTab) -> URL? { tab.url ?? tab.pendingURL ?? tab.lastAttemptedURL }

    private static func address(_ tab: BrowserTab) -> String? {
        guard let url = page(of: tab), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.string
    }
}

/// the folders Tidy Tabs files: from what the loose tabs share, each new one named by the model when it can
final class SortTabsPlan {
    struct Folder {
        let id = UUID()
        var name: String
        var tabs: [BrowserTab]
        /// the folder already in the sidebar these tabs join; nil makes a new one
        let existing: TabFolder.ID?
        fileprivate var shares: [String] = []
    }

    let space: Space
    private(set) var folders: [Folder] = []
    private(set) var isSorting = true
    /// the tabs Close Duplicates would close
    private(set) var duplicates: [BrowserTab] = []

    init(space: Space) { self.space = space }

    /// the plan from what the tabs share, at once; then each new folder's name from the model
    func sort(index: FullTextIndex? = nil, selected: BrowserTab.ID? = nil) async {
        let loose = SortTabs.loose(in: space)
        duplicates = SortTabs.duplicates(in: loose, preferring: selected)
        let filed = space.folders.filter { $0.live == nil }.flatMap { folder in
            space.tabIDs(under: .folder(folder.id)).compactMap { id in space.tabs.first { $0.id == id }.map { (tab: $0, folder: folder) } }
        }
        let tabs = loose + filed.map(\.tab)
        let items = await SortTabs.items(tabs, index: index, readsPages: !SpaceLock.shared.isLocked(space))
        var groups = await Task.detached { SortGrouping.groups(items) }.value
        if groups.isEmpty { groups = SortPlan.bySite(Array(items.prefix(loose.count))).map { ($0, []) } }
        folders = groups.compactMap { group -> Folder? in
            let fresh = group.folder.members.filter { $0 < loose.count }.map { tabs[$0] }
            // a group around tabs already filed sends its loose ones to the folder holding most of them
            let homes = group.folder.members.filter { $0 >= loose.count }.map { filed[$0 - loose.count].folder }
            let home = Dictionary(grouping: homes, by: \.id).max { ($0.value.count, $0.key.uuidString) < ($1.value.count, $1.key.uuidString) }?.value.first
            guard fresh.count >= (home == nil ? 2 : 1) else { return nil }
            return Folder(name: home?.name ?? group.folder.name, tabs: fresh, existing: home?.id, shares: group.shares)
        }
        isSorting = false
        for id in folders.filter({ $0.existing == nil && !$0.shares.isEmpty }).map(\.id) {
            guard let folder = folders.first(where: { $0.id == id }) else { continue }
            let titles = folder.tabs.prefix(3).map { String((Addons.intelligence?.titleCore($0.displayTitle) ?? $0.displayTitle).prefix(48)) }
            let hosts = folder.tabs.compactMap { ($0.url ?? $0.pendingURL)?.host() }
            guard let name = SortTabs.accepted(await SortTabs.namer(folder.shares, titles), shares: folder.shares, hosts: hosts),
                let at = folders.firstIndex(where: { $0.id == id })
            else { continue }
            if let same = folders.firstIndex(where: { $0.id != id && $0.existing == nil && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                folders[same].tabs += folders.remove(at: at).tabs
            } else {
                folders[at].name = name
            }
        }
    }
}

/// one sort's line in the sidebar
struct TidyNote: Equatable {
    let id = UUID()
    let text: String
    /// the undo serial of the sort it reports, while one was filed
    let act: Int?
}

extension TabManager {
    /// Today tabs loose at the top level before the sidebar offers to sort them
    static let sortOfferCount = 6

    /// Tidy Tabs: the plan is filed as soon as it is ready, as one ⌘Z, and the sidebar says what moved
    func tidyTabs() {
        guard kind == .main, !isTidying, !SpaceLock.shared.isLocked(currentSpace) else { return }
        isTidying = true
        let plan = SortTabsPlan(space: currentSpace)
        let index = UserDefaults.standard.bool(forKey: FullTextIndex.enabledKey) ? currentProfile.pageIndex : nil
        Task {
            if Addons.canRun(IntelligenceKeys.sortTabs) { await Addons.intelligence?.prewarmSorting() }
            await plan.sort(index: index, selected: selectedTabID)
            isTidying = false
            // the window's ⌘Z must outlive the plan, and a space locked meanwhile stays as it was
            guard BrowserWindows.shared.window(of: self) != nil, spaces.contains(where: { $0 === plan.space }),
                !SpaceLock.shared.isLocked(plan.space)
            else { return }
            (undo as? BrowserUndo)?.endOpen()
            let moved = plan.folders.isEmpty ? (0, 0) : withAnimation(Motion.pop) { sortTabs(plan) }
            let note = switch moved {
            case (0, _): plan.duplicates.isEmpty ? "No loose tabs here belong together" : "No loose tabs here belong together, but some repeat"
            case (1, _): "Tidied 1 tab into a folder"
            case (let tabs, 1): "Tidied \(tabs) tabs into a folder"
            case (let tabs, let folders): "Tidied \(tabs) tabs into \(folders) folders"
            }
            let shown = TidyNote(text: note, act: moved.0 > 0 ? (undo as? BrowserUndo)?.undoSerial : nil)
            tidyNote = shown
            AccessibilityNotification.Announcement(note).post()
            if isSidebarCollapsed { sidebarGlanceRequest += 1 }
            try? await Task.sleep(for: .seconds(8))
            if tidyNote == shown { tidyNote = nil }
        }
    }

    /// files each folder's tabs that are still loose, new folders at the top of Today, as one ⌘Z;
    /// returns the tabs filed and the folders they went into
    @discardableResult
    func sortTabs(_ plan: SortTabsPlan) -> (tabs: Int, folders: Int) {
        let space = plan.space
        undo.beginUndoGrouping()
        let moved = recordingLayout("Tidy Tabs") {
            var made = 0, filed = 0, homes = 0
            for folder in plan.folders {
                let wanted = Set(folder.tabs.map(\.id))
                let members = SortTabs.loose(in: space).map(\.id).filter(wanted.contains)
                guard !members.isEmpty else { continue }
                let home = folder.existing.flatMap(space.folder) ?? newFolder(named: folder.name, at: made, space: space)
                guard let home else { continue }
                if folder.existing == nil { made += 1 }
                for id in members { space.moveEntry(.tab(id), to: .folder(home.id), at: home.children.count) }
                filed += members.count
                homes += 1
            }
            space.normalizeTree()
            return (filed, homes)
        }
        undo.setActionName("Tidy Tabs")
        undo.endUndoGrouping()
        scheduleSave()
        return moved
    }

    /// the current space's unpinned tabs outside splits that repeat another's address
    var duplicateTabs: [BrowserTab] {
        let space = currentSpace
        guard !SpaceLock.shared.isLocked(space) else { return [] }
        return SortTabs.duplicates(
            in: space.todayTabs.filter { space.splitGroup(containing: $0.id) == nil }, preferring: selectedTabID)
    }

    /// closes every duplicate as one act, so one ⌘Z brings them all back
    func closeDuplicateTabs() {
        let doomed = duplicateTabs
        guard !doomed.isEmpty else { return }
        let act = ClosedAct(name: "Close Duplicate Tabs")
        for tab in doomed { close(tab, act: act, wakesSuccessor: false) }
        prepareCurrentSpace()
    }
}

extension Space {
    /// Today's tabs outside any folder, counted without reading a tab
    var looseTodayCount: Int {
        todayEntries.count { if case .tab = $0 { true } else { false } }
    }
}
