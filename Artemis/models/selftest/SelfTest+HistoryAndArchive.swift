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
    static func testHistoryAndArchive(manager: TabManager) async {
        let history = manager.history
        let before = history.entries.count
        history.record(url: URL(string: "https://selftest.example.com/a")!, title: "A")
        record("history: records a visit", history.entries.count == before + 1)
        history.record(url: URL(string: "https://selftest.example.com/a")!, title: "A")
        record("history: repeat visit dedupes", history.entries.count == before + 1)
        record("history: search finds it", !HistoryStore.search("selftest.example", in: [history]).isEmpty)

        // a ranged clear must leave older entries alone
        history.clear(since: Date(timeIntervalSinceNow: -60))
        record(
            "history: ranged clear removes recent only",
            !history.entries.contains { $0.url.host() == "selftest.example.com" })

        let spa = manager.newTab(url: nil, select: false)
        let start = URL(string: "https://spa.selftest.example/start")!
        let next = URL(string: "https://spa.selftest.example/next")!
        await navigate(spa, to: start)
        _ = try? await spa.webView.evaluateJavaScript("history.pushState({}, '', '/next'); 0")
        await settle { history.entries.contains { $0.url == next } }
        record(
            "history: a page a site moves to by pushState is recorded",
            history.entries.contains { $0.url == start } && history.entries.contains { $0.url == next },
            history.entries.prefix(3).map(\.url.absoluteString).joined(separator: " "))
        _ = try? await spa.webView.evaluateJavaScript("document.title = 'Pushed page'; 0")
        await settle { history.entries.first { $0.url == next }?.title == "Pushed page" }
        let pushedTitle = history.entries.first { $0.url == next }?.title
        record("history: a pushed page takes the title it settles on", pushedTitle == "Pushed page", pushedTitle ?? "none")
        _ = try? await spa.webView.evaluateJavaScript("history.pushState({}, ''); history.pushState({}, ''); 0")
        try? await Task.sleep(for: .milliseconds(300))
        let samePushVisits = history.entries.first { $0.url == next }?.visitCount
        record(
            "history: a pushState that keeps the address counts no visit", samePushVisits == 1,
            samePushVisits.map(String.init) ?? "none")
        _ = try? await spa.webView.evaluateJavaScript("history.replaceState({}, '', '/start'); 0")
        await settle { spa.webView.url == start }
        let movedAway = spa.webView.url == start
        _ = try? await spa.webView.evaluateJavaScript("history.pushState({}, '', '/next'); 0")
        await settle { history.entries.first { $0.url == next }?.visitCount == 2 }
        let againVisits = history.entries.first { $0.url == next }?.visitCount
        record(
            "history: a page pushed again after its address moved away counts another visit",
            movedAway && againVisits == 2,
            "moved \(movedAway) \(spa.webView.url?.path() ?? "nil") \(againVisits.map(String.init) ?? "none")")
        let moved = URL(string: "https://spa.selftest.example/moved")!
        spa.webView.loadHTMLString(
            "<html><title>Moving</title><body><script>history.pushState({}, '', '/moved')</script></body></html>",
            baseURL: URL(string: "https://spa.selftest.example/loading")!)
        await settle { spa.url == moved && !spa.isLoading && history.entries.contains { $0.url == moved } }
        // the load's own finish records after its loading flag drops
        try? await Task.sleep(for: .milliseconds(300))
        let visits = history.entries.first { $0.url == moved }?.visitCount
        record("history: a pushState while the page loads counts one visit", visits == 1, visits.map(String.init) ?? "none")
        manager.close(spa)
        history.forget { $0.url.host() == "spa.selftest.example" }

        // a page the 5,000 cap trims in the same merge never came across
        let capFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("selftest-merge-cap.json")
        let full = HistoryStore(
            fileURL: capFile,
            entries: (0..<5000).map {
                HistoryEntry(url: URL(string: "https://cap\($0).selftest.example/")!, title: "", lastVisited: Date(), visitCount: 1)
            })
        let older = HistoryEntry(
            url: URL(string: "https://older.selftest.example/")!, title: "", lastVisited: .distantPast, visitCount: 1)
        record("history: a merge the cap trims at once reports nothing added", full.merge([older]) == 0)
        full.saveNow(keepsBackup: false)
        try? FileManager.default.removeItem(at: capFile)

        // a corrupt saved file can carry negative counts; ranking must still score them
        let corrupt = try? JSONDecoder().decode(HistoryEntry.self, from: Data("""
            {"url": "https://corrupt.selftest.example/", "title": "Corrupt", "lastVisited": 0, "visitCount": 1, "typedCount": -5}
            """.utf8))
        let corruptFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("selftest-corrupt-history.json")
        let corruptStore = HistoryStore(fileURL: corruptFile, entries: corrupt.map { [$0] } ?? [])
        let needle = CommandMatcher.needle("corrupt")
        record("history: an entry with a negative count still ranks",
            corruptStore.rankedMatches(needle, mask: CommandMatcher.mask(needle), limit: 5).count == 1
                && (corrupt?.frecency(now: Date()) ?? -1) >= 0)
        try? FileManager.default.removeItem(at: corruptFile)

        let archive = manager.archive
        let archiveBefore = archive.entries.count
        let old = URL(string: "https://selftest.example.com/old")!
        let filed = UUID()
        archive.add(id: filed, url: old, title: "Old", spaceName: "Test", name: nil)
        record("archive: adds an entry", archive.entries.count == archiveBefore + 1)
        archive.add(id: filed, url: old, title: "Old Again", spaceName: "Test", name: nil)
        record(
            "archive: one tab filed twice is one entry, the later",
            archive.entries.count { $0.id == filed } == 1 && archive.entries.first { $0.id == filed }?.title == "Old Again")
        archive.clear(since: Date(timeIntervalSinceNow: -60))
        // by the entry, not by the count: the five-minute auto-archive sweep can file tabs
        // of its own mid-run
        record(
            "archive: ranged clear removes it",
            !archive.entries.contains { $0.url.absoluteString == "https://selftest.example.com/old" })
    }

    // MARK: - Content blocking
}
#endif
