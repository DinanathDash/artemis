// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

extension ImportModel {
    /// what one import added, each as it stood when it landed
    struct Receipt {
        var source: String
        var at = Date()
        var profiles: [Profile.ID] = []
        var spaces: [UUID: String] = [:]
        var folders: [UUID: String] = [:]
        var tabs: [UUID: String] = [:]
        var archive: Set<UUID> = []
        /// pages it added, and pages it merged into, as they stood just before; `at` is when that profile's history landed
        var history: [Profile.ID: (fresh: Set<URL>, was: [HistoryEntry], at: Date)] = [:]
        var cookies: [Profile.ID: [HTTPCookie]] = [:]
        var logins: [SavedLogin] = []
        var passkeys: [SavedPasskey] = []
        var addresses: [SavedAddress] = []
        var cards: [SavedCard] = []
        var searches: [Bang] = []
        /// refusals it stored, by profile, all by `refusedAt`
        var refusedAt = Date.distantPast
        var permissions: [Profile.ID: [(origin: String, kind: SitePermission)]] = [:]
        /// the kinds it turned off on each site, and the site's choices as it left them
        var unblocked: [String: (kinds: [BlockingKind], left: [BlockingKind: Bool])] = [:]
        /// each new profile's folder as the import left it, by top-level name; missing when it couldn't be read
        var files: [Profile.ID: Set<String>] = [:]
    }

    /// what Remove What Was Imported takes out, by kind and name, and what stays because it changed since
    struct Removal {
        var going: [(kind: String, names: [String])] = []
        var staying: [(kind: String, names: [String])] = []
        /// the list changed between review and Remove, and is shown again
        var changed = false
        fileprivate var shut: Set<UUID> = []
        fileprivate var unlocked: Set<OwnerUnlock.Kind> = []
        fileprivate var spaces: [Space] = []
        fileprivate var tabs: Set<UUID> = []
        fileprivate var folders: Set<UUID> = []
        fileprivate var archive: Set<UUID> = []
        fileprivate var history: [(store: HistoryStore, fresh: Set<URL>, was: [HistoryEntry])] = []
        fileprivate var cookies: [(profile: Profile.ID, store: WKHTTPCookieStore, cookies: [HTTPCookie])] = []
        fileprivate var logins: [SavedLogin] = []
        fileprivate var passkeys: [SavedPasskey] = []
        fileprivate var addresses: [SavedAddress] = []
        fileprivate var cards: [SavedCard] = []
        fileprivate var searches: Set<String> = []
        fileprivate var permissions: [(store: SitePermissionStore, origin: String, kind: SitePermission)] = []
        fileprivate var unblocked: [(site: String, kinds: [BlockingKind])] = []
        fileprivate var profiles: [Profile] = []
    }

    /// each tab's space and folder, or "favourite"
    private static func places(_ manager: TabManager) -> [UUID: String] {
        var out: [UUID: String] = [:]
        for space in manager.spaces {
            for tab in space.tabs { out[tab.id] = space.id.uuidString }
            for folder in space.folders {
                for case .tab(let id) in folder.children { out[id] = "\(space.id)|\(folder.id)" }
            }
        }
        for profile in manager.profiles { for tab in profile.essentials { out[tab.id] = "favourite|\(profile.id)" } }
        return out
    }

    /// where a tab sits and what it shows; any change after the import keeps it
    private static func stamp(_ tab: BrowserTab, at place: String?) -> String {
        let page = tab.isPinned ? "\(tab.isOffPinnedURL)" : (tab.url ?? tab.pendingURL)?.absoluteString ?? ""
        return [place ?? "", tab.pinnedURL?.absoluteString ?? "", page, tab.customName ?? ""].joined(separator: "|")
    }

    private static func stamp(_ folder: TabFolder, in space: Space) -> String { "\(space.id)|\(folder.name)" }

    private static func stamp(_ space: Space) -> String { "\(space.profileID)|\(space.name)" }

    /// a profile folder's top-level names, a store's backups and writes in flight named as the store; none when there is no folder, nil when it can't be read
    static func names(in id: Profile.ID) -> Set<String>? {
        let folder = Profile.directory(for: id).path
        var names: Set<String>? = []
        // read between the queued writes and folder removals, never during one
        AppStorageLocation.enqueueDurableNow {
            guard FileManager.default.fileExists(atPath: folder) else { return }
            names = (try? FileManager.default.contentsOfDirectory(atPath: folder)).map { Set($0.map { $0.replacing(/(\.bak(-next)?)?(\.sb-\w+-\w+)?$/, with: "") }) }
        }
        return names
    }

    /// the tabs, favourites, folders, spaces and archive entries there are now
    static func layout(_ manager: TabManager) -> (spaces: Set<UUID>, folders: Set<UUID>, tabs: Set<UUID>, archive: Set<UUID>) {
        (
            Set(manager.spaces.map(\.id)), Set(manager.spaces.flatMap(\.folders).map(\.id)),
            Set(manager.spaces.flatMap(\.tabs).map(\.id) + manager.profiles.flatMap(\.essentials).map(\.id)),
            Set(manager.profiles.flatMap(\.archive.entries).map(\.id))
        )
    }

    /// what the structure step added, as it stands right after landing
    func note(_ manager: TabManager, since before: (spaces: Set<UUID>, folders: Set<UUID>, tabs: Set<UUID>, archive: Set<UUID>)) {
        let now = Self.layout(manager)
        let places = Self.places(manager)
        for space in manager.spaces {
            if !before.spaces.contains(space.id) { receipt?.spaces[space.id] = Self.stamp(space) }
            for folder in space.folders where !before.folders.contains(folder.id) {
                receipt?.folders[folder.id] = Self.stamp(folder, in: space)
            }
        }
        for tab in manager.spaces.flatMap(\.tabs) + manager.profiles.flatMap(\.essentials) where !before.tabs.contains(tab.id) {
            receipt?.tabs[tab.id] = Self.stamp(tab, at: places[tab.id])
        }
        receipt?.archive.formUnion(now.archive.subtracting(before.archive))
    }

    var canTakeBack: Bool {
        guard let receipt else { return false }
        return !(receipt.profiles.isEmpty && receipt.spaces.isEmpty && receipt.folders.isEmpty && receipt.tabs.isEmpty
            && receipt.archive.isEmpty && receipt.history.isEmpty && receipt.cookies.isEmpty && receipt.logins.isEmpty
            && receipt.passkeys.isEmpty && receipt.addresses.isEmpty && receipt.cards.isEmpty && receipt.searches.isEmpty
            && receipt.permissions.isEmpty && receipt.unblocked.isEmpty)
    }

    /// works out what can go, asking for a locked space's or the saved secrets' unlock first
    func reviewTakeBack(in manager: TabManager) async {
        guard let receipt, case .done = phase else { return }
        let shut = await askUnlock(receipt, in: manager, besides: [])
        let all = await plan(receipt, in: manager, shut: shut, unlocked: Set(OwnerUnlock.Kind.allCases))
        var unlocked: Set<OwnerUnlock.Kind> = []
        for (kind, wanted) in [(OwnerUnlock.Kind.passwords, !(all.logins.isEmpty && all.passkeys.isEmpty)), (.cards, !all.cards.isEmpty),
            (.addresses, !all.addresses.isEmpty)]
        where wanted {
            if await OwnerUnlock.authenticate(kind, "remove what came in from \(receipt.source)", everyTime: true) { unlocked.insert(kind) }
        }
        removal = await plan(receipt, in: manager, shut: shut, unlocked: unlocked)
        phase = .reviewing
    }

    /// the locked spaces holding this import that stay shut, asking each one not already in `shut` to unlock
    private func askUnlock(_ receipt: Receipt, in manager: TabManager, besides shut: Set<UUID>) async -> Set<UUID> {
        var shut = shut
        for space in manager.spaces where SpaceLock.shared.isLocked(space) && !shut.contains(space.id) {
            let filed = ArchiveStore.filed(by: [space])
            let touched =
                receipt.spaces[space.id] != nil || space.tabs.contains { receipt.tabs[$0.id] != nil }
                || space.folders.contains { receipt.folders[$0.id] != nil }
                || manager.profiles.contains { $0.archive.entries.contains { receipt.archive.contains($0.id) && filed($0) } }
            if touched, !(await SpaceLock.shared.unlock(space, to: "remove what came in from \(receipt.source)")) { shut.insert(space.id) }
        }
        return shut
    }

    /// what goes and what stays, given the spaces left locked and the secrets unlocked
    private func plan(_ receipt: Receipt, in manager: TabManager, shut: Set<UUID>, unlocked: Set<OwnerUnlock.Kind>) async -> Removal {
        // every await comes first: what goes is worked out in one go, with nothing opened or moved under it
        var jars: [Profile.ID: Set<String>] = [:]
        for id in Set(receipt.cookies.keys).union(receipt.profiles) {
            guard let store = manager.core.profile(id)?.dataStore.httpCookieStore else { continue }
            jars[id] = Set(await store.allCookies().map { "\(Self.slot($0))|\($0.value)" })
        }
        let shut = shut.union(manager.spaces.filter(SpaceLock.shared.isLocked).map(\.id))
        var out = Removal(shut: shut, unlocked: unlocked)
        var going: [String: [String]] = [:]
        var staying: [String: [String]] = [:]

        let places = Self.places(manager)
        for space in manager.spaces {
            for tab in space.tabs where receipt.tabs[tab.id] != nil && shut.contains(space.id) {
                staying["Tabs", default: []].append("\(tab.displayTitle), in a locked space")
            }
        }
        for tab in manager.spaces.filter({ !shut.contains($0.id) }).flatMap(\.tabs) + manager.profiles.flatMap(\.essentials) {
            guard let then = receipt.tabs[tab.id] else { continue }
            let kind = tab.isEssential ? "Favourites" : "Tabs"
            if Self.stamp(tab, at: places[tab.id]) != then {
                staying[kind, default: []].append("\(tab.displayTitle), changed since")
            } else {
                out.tabs.insert(tab.id)
                going[kind, default: []].append(tab.displayTitle)
            }
        }
        for space in manager.spaces {
            func empties(_ entries: [SidebarEntry]) -> Bool {
                entries.allSatisfy { entry in
                    switch entry {
                    case .tab(let id): out.tabs.contains(id)
                    case .folder(let id): out.folders.contains(id)
                    }
                }
            }
            let intact = space.folders.filter { receipt.folders[$0.id] == Self.stamp($0, in: space) && !shut.contains(space.id) }
            // a folder of folders goes once its children have
            while let folder = intact.first(where: { !out.folders.contains($0.id) && empties($0.children) }) {
                out.folders.insert(folder.id)
            }
            for folder in space.folders where receipt.folders[folder.id] != nil {
                if out.folders.contains(folder.id) {
                    going["Folders", default: []].append(folder.name)
                } else {
                    let why =
                        shut.contains(space.id)
                        ? "in a locked space" : receipt.folders[folder.id] != Self.stamp(folder, in: space) ? "changed since" : "holds what stays"
                    staying["Folders", default: []].append("\(folder.name), \(why)")
                }
            }
            guard let then = receipt.spaces[space.id] else { continue }
            // the import makes no routing rules, so one sending links here was made since
            let routed = RoutingStore.shared.rules.contains { $0.spaceID == space.id }
            if then == Self.stamp(space), !shut.contains(space.id), !routed, space.tabs.allSatisfy({ out.tabs.contains($0.id) }),
                space.folders.allSatisfy({ out.folders.contains($0.id) })
            {
                out.spaces.append(space)
                going["Spaces", default: []].append(space.name)
            } else {
                let why =
                    shut.contains(space.id) ? "locked" : then != Self.stamp(space) ? "changed since" : routed ? "links route to it" : "holds what stays"
                staying["Spaces", default: []].append("\(space.name), \(why)")
            }
        }
        // deleteSpace keeps the last space
        if out.spaces.count == manager.spaces.count, let last = out.spaces.popLast() {
            if let i = going["Spaces"]?.lastIndex(of: last.name) { going["Spaces"]?.remove(at: i) }
            staying["Spaces", default: []].append("\(last.name), emptied, as the only space")
        }
        let archived = manager.profiles.flatMap(\.archive.entries).filter { receipt.archive.contains($0.id) }
        let held = ArchiveStore.filed(by: manager.spaces.filter { shut.contains($0.id) })
        out.archive = Set(archived.filter { !held($0) }.map(\.id))
        if !out.archive.isEmpty { going["Archived tabs"] = archived.filter { out.archive.contains($0.id) }.map(\.title) }
        staying["Archived tabs", default: []] += archived.filter(held).map { "\($0.title), in a locked space" }

        for (id, landed) in receipt.history {
            guard let store = manager.core.profile(id)?.history else { continue }
            let now = Dictionary(store.entries.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            let untouched = { (url: URL) in now[url].map { $0.lastVisited <= landed.at } ?? false }
            let fresh = landed.fresh.filter(untouched)
            let was = landed.was.filter { untouched($0.url) }
            going["History", default: []] += fresh.map(\.absoluteString).sorted()
            staying["History", default: []] +=
                (landed.fresh.subtracting(fresh).filter { now[$0] != nil } + landed.was.map(\.url).filter { !untouched($0) })
                .map { "\($0.absoluteString), visited since" }.sorted()
            out.history.append((store, fresh, was))
        }

        for (id, written) in receipt.cookies {
            guard let store = manager.core.profile(id)?.dataStore.httpCookieStore, let now = jars[id] else { continue }
            let same = written.filter { now.contains("\(Self.slot($0))|\($0.value)") }
            let sites = Dictionary(grouping: same, by: { $0.domain.trimmingCharacters(in: ["."]) })
            going["Sites' cookies", default: []] += sites.keys.sorted().map { "\($0): \(sites[$0]!.map(\.name).sorted().joined(separator: ", "))" }
            let changed = Set(written.filter { !same.contains($0) }.map { $0.domain.trimmingCharacters(in: ["."]) })
            staying["Sites' cookies", default: []] += changed.sorted().map { "\($0), changed since" }
            out.cookies.append((id, store, same))
        }

        let passwords = PasswordStore.shared
        let autofill = AutofillStore.shared
        out.logins = receipt.logins.filter(passwords.logins.contains)
        out.passkeys = receipt.passkeys.filter(passwords.passkeys.contains)
        out.addresses = receipt.addresses.filter(autofill.addresses.contains)
        out.cards = receipt.cards.filter(autofill.cards.contains)
        func login(_ login: SavedLogin) -> String { login.username.isEmpty ? login.host : "\(login.host), \(login.username)" }
        func passkey(_ passkey: SavedPasskey) -> String { "\(passkey.rpID), \(passkey.userName) (passkey)" }
        staying["Passwords", default: []] +=
            receipt.logins.filter { kept in passwords.logins.contains { $0.id == kept.id && $0 != kept } }.map { "\(login($0)), changed since" }
            + receipt.passkeys.filter { kept in passwords.passkeys.contains { $0.id == kept.id && $0 != kept } }
            .map { "\(passkey($0)), changed since" }
        staying["Addresses", default: []] +=
            receipt.addresses.filter { kept in autofill.addresses.contains { $0.id == kept.id && $0 != kept } }.map { "\($0.name), changed since" }
        staying["Cards", default: []] +=
            receipt.cards.filter { kept in autofill.cards.contains { $0.id == kept.id && $0 != kept } }.map { "\($0.label), changed since" }
        if !(out.logins.isEmpty && out.passkeys.isEmpty), !unlocked.contains(.passwords) {
            staying["Passwords", default: []] += out.logins.map { "\(login($0)), not unlocked" } + out.passkeys.map { "\(passkey($0)), not unlocked" }
            (out.logins, out.passkeys) = ([], [])
        }
        if !out.cards.isEmpty, !unlocked.contains(.cards) {
            staying["Cards", default: []] += out.cards.map { "\($0.label), not unlocked" }
            out.cards = []
        }
        if !out.addresses.isEmpty, !unlocked.contains(.addresses) {
            staying["Addresses", default: []] += out.addresses.map { "\($0.name), not unlocked" }
            out.addresses = []
        }
        going["Passwords"] = out.logins.map(login) + out.passkeys.map(passkey)
        going["Addresses"] = out.addresses.map(\.name)
        going["Cards"] = out.cards.map(\.label)

        let searches = receipt.searches.filter(Bangs.custom.contains)
        out.searches = Set(searches.map(\.trigger))
        going["Site searches"] = searches.map(\.trigger)
        staying["Site searches"] = receipt.searches.filter { kept in !searches.contains(kept) && Bangs.custom.contains { $0.trigger == kept.trigger } }
            .map { "\($0.trigger), changed since" }

        for (id, refusals) in receipt.permissions {
            guard let store = manager.core.profile(id)?.sitePermissions else { continue }
            for (origin, kind) in refusals {
                let name = "\(origin), \(kind.label.lowercased())"
                if store.decision(for: origin, kind, ephemeral: false) == .deny, store.records[origin].map({ $0.updated <= receipt.refusedAt }) == true {
                    out.permissions.append((store, origin, kind))
                    going["Site permissions", default: []].append(name)
                } else {
                    staying["Site permissions", default: []].append("\(name), changed since")
                }
            }
        }

        for (site, landed) in receipt.unblocked.sorted(by: { $0.key < $1.key }) {
            if ContentBlocker.shared.siteChoices[site] ?? [:] == landed.left {
                out.unblocked.append((site, landed.kinds))
                going["Blocking off", default: []].append(site)
            } else {
                staying["Blocking off", default: []].append("\(site), changed since")
            }
        }

        // a new profile goes only when nothing but this import lives in it
        for id in receipt.profiles {
            guard let profile = manager.core.profile(id) else { continue }
            let jar = profile.dataStore.httpCookieStore
            let taking = Set(out.cookies.filter { $0.store === jar }.flatMap(\.cookies).map { "\(Self.slot($0))|\($0.value)" })
            let foreign = jars[id].map { !$0.isSubset(of: taking) } ?? true
            // anything else kept in its folder since, except the stores read entry by entry below
            let gained = Self.names(in: id).flatMap { now in
                receipt.files[id].map { now.subtracting($0).subtracting(["history.json", "archive.json", "permissions.json"]) }
            }
            let alone =
                !foreign && gained?.isEmpty == true
                && manager.spaces.allSatisfy { space in space.profileID != id || out.spaces.contains { $0 === space } }
                && profile.essentials.allSatisfy { out.tabs.contains($0.id) }
                && profile.archive.entries.allSatisfy { out.archive.contains($0.id) }
                && !ExtensionManager.shared.installed.contains { $0.profiles.contains(id) }
                && !BrowserWindows.shared.allManagers.contains { $0.kind == .incognito && $0.currentSpace.profileID == id }
                && profile.history.entries.allSatisfy { entry in out.history.contains { $0.store === profile.history && $0.fresh.contains(entry.url) } }
                && passwords.logins.allSatisfy { $0.profile != id || out.logins.contains($0) }
                && passwords.passkeys.allSatisfy { $0.profile != id || out.passkeys.contains($0) }
                && autofill.addresses.allSatisfy { $0.profile != id || out.addresses.contains($0) }
                && autofill.cards.allSatisfy { $0.profile != id || out.cards.contains($0) }
                && profile.sitePermissions.records.values.allSatisfy { record in
                    record.decisions.keys.allSatisfy { kind in out.permissions.contains { $0.store === profile.sitePermissions && $0.origin == record.origin && $0.kind == kind } }
                }
            if alone {
                out.profiles.append(profile)
                going["Profiles", default: []].append(profile.name)
            } else {
                staying["Profiles", default: []].append("\(profile.name), holds more than this import")
            }
        }

        let order = [
            "Profiles", "Spaces", "Folders", "Tabs", "Favourites", "Archived tabs", "History", "Sites' cookies", "Passwords", "Site searches",
            "Addresses", "Cards", "Site permissions", "Blocking off",
        ]
        out.going = order.compactMap { kind in going[kind].flatMap { $0.isEmpty ? nil : (kind, $0) } }
        out.staying = order.compactMap { kind in staying[kind].flatMap { $0.isEmpty ? nil : (kind, $0) } }
        return out
    }

    func cancelTakeBack() {
        removal = nil
        phase = .done(landed)
    }

    /// takes out exactly what the review listed, or shows the list again if it changed since
    func takeBack(in manager: TabManager) async {
        guard let reviewed = removal, let receipt, phase == .reviewing else { return }
        // no Cancel or second Remove while it waits, but Stop returns to the list until anything goes;
        // a space relocked since the review asks again, and stays if refused
        (stopping, phase) = (false, .working("Removing…"))
        let shut = await askUnlock(receipt, in: manager, besides: reviewed.shut)
        var removal = await plan(receipt, in: manager, shut: shut, unlocked: reviewed.unlocked)
        if stopping {
            (stopping, phase) = (false, .reviewing)
            return
        }
        // tabs compare by id, as a page or the namer retitles them; history and the archive may lose only what they no longer hold
        let promised = { (r: Removal) in
            (r.going.filter { !["Tabs", "Favourites", "History", "Archived tabs"].contains($0.kind) }.map { [$0.kind] + $0.names }, r.tabs)
        }
        let pages = { (r: Removal) in Set(r.history.flatMap { $0.fresh }) }
        let dropped = pages(reviewed).subtracting(pages(removal))
        let unfiled = reviewed.archive.subtracting(removal.archive)
        guard promised(removal) == promised(reviewed), pages(removal).isSubset(of: pages(reviewed)),
            !removal.history.contains(where: { $0.store.entries.contains { dropped.contains($0.url) } }),
            removal.archive.isSubset(of: reviewed.archive), !manager.profiles.contains(where: { $0.archive.entries.contains { unfiled.contains($0.id) } })
        else {
            removal.changed = true
            self.removal = removal
            phase = .reviewing
            return
        }
        self.removal = nil
        self.receipt = nil
        manager.forgetImported(spaces: removal.spaces, tabs: removal.tabs, folders: removal.folders)
        for profile in manager.profiles { profile.archive.forget { removal.archive.contains($0.id) } }
        for (store, fresh, was) in removal.history { store.takeBack(fresh, restoring: was) }
        for login in removal.logins { PasswordStore.shared.delete(login) }
        for passkey in removal.passkeys { PasswordStore.shared.delete(passkey) }
        for address in removal.addresses { AutofillStore.shared.delete(address) }
        for card in removal.cards { AutofillStore.shared.delete(card) }
        if !removal.searches.isEmpty { Bangs.setCustom(Bangs.custom.filter { !removal.searches.contains($0.trigger) }) }
        for (store, origin, kind) in removal.permissions { store.forget(origin, kind) }
        for (site, kinds) in removal.unblocked {
            for kind in kinds { ContentBlocker.shared.setBlocks(kind, true, on: site, ephemeral: false) }
        }
        for profile in removal.profiles { manager.deleteProfile(profile) }
        // the one await, after all else went in one turn: a cookie goes only while it holds what the import wrote
        let deleted = Set(removal.profiles.map(\.id))
        var cut = false
        for (profile, store, cookies) in removal.cookies where !deleted.contains(profile) {
            for start in stride(from: 0, to: cookies.count, by: 100) {
                guard !stopping else {
                    cut = true
                    break
                }
                let now = Set(await store.allCookies().map { "\(Self.slot($0))|\($0.value)" })
                for cookie in cookies[start..<min(start + 100, cookies.count)] where now.contains("\(Self.slot(cookie))|\(cookie.value)") {
                    await store.deleteCookie(cookie)
                }
            }
        }
        tookBack = true
        let gone = removal.going.map { "\($0.names.count) \($0.kind.lowercased())" }
        landed = [.ok("Removed \(gone.formatted(.list(type: .and)))")]
            + removal.staying.map { .note("\($0.kind) stayed: \($0.names.joined(separator: "; "))") }
            + (cut ? [.note("Stopped before every site's cookies went")] : [])
        stopping = false
        phase = .done(landed)
    }
}
