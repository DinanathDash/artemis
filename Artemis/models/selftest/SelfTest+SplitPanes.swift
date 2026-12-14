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
    private static func paneTabs(_ count: Int, _ name: String, in manager: TabManager) -> [BrowserTab] {
        (0..<count).map { manager.newTab(url: URL(string: "https://\(name).selftest.example/\($0)")!, select: false) }
    }

    /// closing the focused pane of a two-pane split shows the pane that stays
    static func testSplitClose(manager: TabManager) async {
        let tabs = paneTabs(2, "splitclose", in: manager)
        defer { tabs.forEach { manager.close($0) } }
        guard manager.createSplit(tabs, anchor: tabs[0]) != nil else {
            return record("split close: the split is made", false)
        }
        manager.removeFromSplit(tabs[0])
        record(
            "split close: closing the focused pane of a pair shows the other pane",
            manager.selectedTabID == tabs[1].id && manager.currentSpace.splitGroup(containing: tabs[1].id) == nil,
            "shows pane \(tabs.firstIndex { $0.id == manager.selectedTabID } ?? -1)")

        let four = paneTabs(4, "splitreopen", in: manager)
        let ids = Set(four.map(\.id))
        defer { for tab in manager.allTabs where ids.contains(tab.id) { manager.close(tab) } }
        guard let trio = manager.createSplit(Array(four.prefix(3))) else {
            return record("split close: the second split is made", false)
        }
        manager.close(four[2])
        manager.addToSplit(trio, tab: four[3])
        manager.reopenLastClosedTab()
        let live = manager.currentSpace.splitGroup(containing: four[0].id)
        let named = (live?.tabIDs ?? []).map { id in String(four.firstIndex { $0.id == id } ?? -1) }.joined()
        record(
            "split close: ⇧⌘T puts the closed pane back and keeps one added since",
            live?.contains(four[3].id) == true && live?.contains(four[2].id) == true, "panes \(named)")
    }

    /// a selection of more tabs than a split holds still tiles the focused one
    static func testSplitCap(manager: TabManager) async {
        let tabs = paneTabs(SplitGroup.maxPanes + 1, "splitcap", in: manager)
        defer { tabs.forEach { manager.close($0) } }
        let focused = tabs[SplitGroup.maxPanes]
        manager.selectedTabID = focused.id
        manager.selection = Set(tabs.map(\.id))
        manager.createSplitFromSelection()
        record(
            "split cap: tiling more tabs than a split holds keeps the focused one in it",
            manager.currentSpace.splitGroup(containing: focused.id) != nil && manager.selectedTabID == focused.id,
            "focused in split \(manager.currentSpace.splitGroup(containing: focused.id) != nil)")
    }

    /// ⌘1–9 on a split's row
    static func testSplitRowKey(manager: TabManager) async {
        let previous = manager.selectedTabID
        let trio = paneTabs(3, "splitrowkey", in: manager)
        let other = manager.newTab(url: nil, select: false)
        defer {
            for tab in trio + [other] { manager.close(tab) }
            manager.selectedTabID = previous
        }
        guard let group = manager.createSplit(trio) else { return record("split row key: the split is made", false) }
        manager.selectedTabID = trio[2].id
        manager.selectedTabID = other.id
        let rows = manager.essentials.count + (manager.currentSpace.visibleRows.filter {
            if case .folder = $0.kind { false } else { true }
        }.firstIndex { $0.id == "group-\(group.id)" } ?? -100)
        manager.selectSidebarItem(at: rows)
        let back = trio.firstIndex { $0.id == manager.selectedTabID } ?? -1
        manager.selectSidebarItem(at: rows)
        let again = trio.firstIndex { $0.id == manager.selectedTabID } ?? -1
        record(
            "split row key: ⌘1–9 brings a split back on its last-used pane, and leaves it there when shown",
            back == 2 && again == 2, "back on pane \(back), again on pane \(again)")
    }

    /// the split shortcut on a tab in no split pairs it without breaking up another split
    static func testSplitPartner(manager: TabManager) async {
        let home = manager.currentSpace
        let scratch = manager.createSpace(
            name: "Split Partner", icon: "rectangle.split.2x1", appearance: home.appearance, profileID: home.profileID)
        scratch.tabs.removeAll()
        defer {
            manager.isCommandBarVisible = false
            manager.selectSpace(home)
            manager.deleteSpace(scratch)
        }
        let tabs = paneTabs(4, "splitpartner", in: manager)
        guard let group = manager.createSplit([tabs[0], tabs[1]], anchor: tabs[0]) else {
            return record("split partner: the split is made", false)
        }
        manager.clearSelection()
        manager.selectedTabID = tabs[3].id
        manager.toggleSplit()
        let paired = scratch.splitGroup(containing: tabs[3].id)
        record(
            "split partner: the split shortcut on a lone tab leaves another split whole",
            scratch.splitGroups.contains { $0.id == group.id && $0.tabIDs == [tabs[0].id, tabs[1].id] }
                && paired?.tabIDs.contains(tabs[2].id) == true,
            "\(scratch.splitGroups.count) splits, paired with \(paired?.tabIDs.count ?? 0) panes")
    }

    /// the split shortcut with a favourite on screen leaves the split under it alone
    static func testSplitFavourite(manager: TabManager) async {
        let tabs = paneTabs(3, "splitfavourite", in: manager)
        let pick = tabs[2]
        defer {
            manager.removeEssential(pick)
            tabs.forEach { manager.close($0) }
        }
        guard let group = manager.createSplit([tabs[0], tabs[1]], anchor: tabs[0]) else {
            return record("split favourite: the split is made", false)
        }
        manager.toggleEssential(pick)
        manager.focus(pick)
        manager.clearSelection()
        manager.toggleSplit()
        record(
            "split favourite: the split shortcut with a favourite on screen leaves the split under it whole",
            manager.activeEssentialID == pick.id && manager.currentSpace.splitGroups.contains { $0.id == group.id && $0.leafCount == 2 },
            "favourite shown \(manager.activeEssentialID == pick.id), split \(manager.currentSpace.splitGroups.contains { $0.id == group.id })")
    }
}
#endif
