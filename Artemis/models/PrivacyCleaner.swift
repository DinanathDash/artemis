// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// what a clear touches. the downloads list and zoom are shared by all profiles; the rest, certificate
/// exceptions among the permissions, are the chosen profile's.
struct ClearTargets: OptionSet {
    let rawValue: Int

    static let history = ClearTargets(rawValue: 1 << 0)
    static let siteData = ClearTargets(rawValue: 1 << 1)
    static let cache = ClearTargets(rawValue: 1 << 2)
    static let archive = ClearTargets(rawValue: 1 << 3)
    static let downloads = ClearTargets(rawValue: 1 << 4)
    static let zoom = ClearTargets(rawValue: 1 << 5)
    static let permissions = ClearTargets(rawValue: 1 << 6)
    static let pageText = ClearTargets(rawValue: 1 << 7)
    /// saved addresses and cards, card numbers included
    static let autofill = ClearTargets(rawValue: 1 << 8)
    static let agentChats = ClearTargets(rawValue: 1 << 9)

    /// what belongs to every profile at once
    static let shared: ClearTargets = [.downloads, .zoom]
}

/// how far back a clear reaches
enum ClearRange: String, CaseIterable, Identifiable {
    case hour, day, week, all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hour: "the last hour"
        case .day: "the last 24 hours"
        case .week: "the last 7 days"
        case .all: "all time"
        }
    }

    /// the cutoff to pass to the stores; `.distantPast` for "everything"
    var since: Date {
        switch self {
        case .hour: Date(timeIntervalSinceNow: -3600)
        case .day: Date(timeIntervalSinceNow: -86_400)
        case .week: Date(timeIntervalSinceNow: -604_800)
        case .all: .distantPast
        }
    }
}

/// runs a clear over one profile's files and WebKit jar, plus whatever shared
/// stores the targets name.
@MainActor
enum PrivacyCleaner {
    /// cookies, storage and databases: the "you are signed in" half
    private static let storageTypes: Set<String> = [
        WKWebsiteDataTypeCookies,
        WKWebsiteDataTypeLocalStorage,
        WKWebsiteDataTypeSessionStorage,
        WKWebsiteDataTypeIndexedDBDatabases,
        WKWebsiteDataTypeWebSQLDatabases,
        WKWebsiteDataTypeServiceWorkerRegistrations,
    ]

    /// the "make it re-download" half, safe to clear without signing you out
    private static let cacheTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeOfflineWebApplicationCache,
        WKWebsiteDataTypeFetchCache,
    ]

    /// the line under Clear once a clear that left `failed` behind has run
    static func outcome(of failed: ClearTargets, at date: Date) -> String {
        failed.isEmpty ? "Cleared \(date.formatted(date: .omitted, time: .shortened))." : "Couldn't clear page text. Try again."
    }

    /// the targets that couldn't be cleared
    @discardableResult
    static func clear(
        _ targets: ClearTargets, range: ClearRange, in profile: Profile, manager: TabManager
    ) async -> ClearTargets {
        let since = range.since
        var failed: ClearTargets = []
        SpotlightIndex.forget(.profile(profile.id))
        LiveSource.forget(profile.id)

        if targets.contains(.history) {
            profile.history.clear(since: since)
            await Addons.intelligence?.reset()
            // the recently closed stack names pages too; a space since deleted counts as this profile's
            func isCleared(_ space: UUID, _ closedAt: Date) -> Bool {
                closedAt >= since && (manager.spaces.first { $0.id == space }?.profileID ?? profile.id) == profile.id
            }
            manager.forgetClosed(where: isCleared)
            // the empty command bar lists recent searches word for word; they carry no time, so any clear takes them
            profile.inputHistory.searches.forEach(profile.inputHistory.forgetSearch)
            // the command bar's learned inputs, each tab's back/forward list, the model's tab
            // names and what ⌘Z holds are history too, but untimestamped: only a full clear takes them
            if range == .all {
                manager.clearAllUndo()
                profile.inputHistory.clear()
                TabNameStore.shared.clearAllGenerated()
                for tab in profile.essentials + manager.spaces.filter({ $0.profileID == profile.id }).flatMap(\.tabs) {
                    tab.forgetSessionHistory()
                    TabStateStore.remove(tab.id, immediately: true)
                }
            }
        }
        // an icon on disk names a site visited, and is only a cache
        if !targets.isDisjoint(with: [.history, .cache]) { FaviconStore.shared.removeIcons(since: since) }
        if targets.contains(.archive) { profile.archive.clear(since: since) }
        // the downloads list, zoom and the per-site consents aren't timestamped: any range
        // clears them all
        if targets.contains(.downloads) { DownloadManager.shared.clearFinished() }
        if targets.contains(.zoom) { ZoomStore.shared.clear() }
        if targets.contains(.permissions) {
            profile.forgetSites()
            profile.certificateTrust.forgetAll()
        }
        // the page text is what those visits said, and the command bar lists it as history
        if !targets.isDisjoint(with: [.history, .pageText]), await !profile.pageIndex.clear(since: since) { failed.insert(.pageText) }
        if targets.contains(.autofill) { AutofillStore.shared.deleteAll(in: profile.id, since: since) }
        if targets.contains(.agentChats) { AgentChats.shared.delete(since: since, in: profile) }

        var types: Set<String> = []
        if targets.contains(.siteData) { types.formUnion(storageTypes) }
        if targets.contains(.cache) { types.formUnion(cacheTypes) }
        guard !types.isEmpty else { return failed }

        await profile.dataStore.removeData(ofTypes: types, modifiedSince: since)
        debugLog("privacy: cleared \(types.count) data types since \(since) in \(profile.name)")
        return failed
    }

    /// how many sites hold data in a profile's jar. a count, not a size: WebKit
    /// reports byte sizes for only some record types
    static func siteRecordCount(in profile: Profile) async -> Int {
        let records = await profile.dataStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return Set(records.map(\.displayName)).count
    }
}
