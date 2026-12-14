// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// Imports, everything ticked, each browser tools/importlab filled under `real/home`, and writes
    /// what landed to `real/report-<browser>.json` for the import matrix.
    static func testImportReal(manager: TabManager) async {
        let root = URL.homeDirectory.appending(path: ".cache/artemis/importflow/real")
        BrowserKeychain.labPassphrase = Data("mock_password".utf8)
        defer { BrowserKeychain.labPassphrase = nil }
        let found = Importers.detect(home: root.appending(path: "home"))
        guard !found.isEmpty else { return record("import real: a filled browser is found", false, root.path) }
        for source in found {
            let model = ImportModel(browsers: [source])
            model.choose(source)
            // a browser whose passwords come only as its own export: the file the filler exported from it
            let export = root.appending(path: "passwords-\(source.name).csv")
            if FileManager.default.fileExists(atPath: export.path) { model.passwordFile = export }
            model.selection = Set(model.available)
            model.run(into: manager)
            await settle(.seconds(300)) {
                if case .working = model.phase { return false }
                return true
            }
            let lines = if case .done(let lines) = model.phase { lines } else { [ImportModel.Line]() }
            var report: [String: Any] = [
                "browser": source.name,
                "detected": source.profiles.map {
                    ["name": $0.name, "history": $0.historyCount, "cookies": $0.cookieCount, "logins": $0.loginCount] as [String: Any]
                },
                "phase": "\(model.phase)",
                "lines": lines.map { "\($0)" },
                "searches": Bangs.custom.map { ["keyword": $0.trigger, "name": $0.name, "template": $0.template] },
                "blocking": ContentBlocker.shared.siteChoices.mapValues { choices in
                    Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value) })
                },
            ]
            var profiles: [[String: Any]] = []
            for profile in manager.profiles { profiles.append(await dump(profile, manager)) }
            report["profiles"] = profiles
            let file = root.appending(path: "report-\(source.name).json")
            let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            record(
                "import real: \(source.name) imports and its report is written",
                !lines.isEmpty && (try? data?.write(to: file)) != nil, "\(model.phase)")
        }
    }

    private static func dump(_ profile: Profile, _ manager: TabManager) async -> [String: Any] {
        let iso = ISO8601DateFormatter()
        func tree(_ entries: [SidebarEntry], in space: Space) -> [Any] {
            entries.compactMap { entry -> Any? in
                switch entry {
                case .tab(let id):
                    space.tabs.first { $0.id == id }.map(tab)
                case .folder(let id):
                    space.folder(id).map {
                        ["folder": $0.name, "expanded": $0.isExpanded, "children": tree($0.children, in: space)] as [String: Any]
                    }
                }
            }
        }
        func tab(_ tab: BrowserTab) -> [String: Any] {
            ["url": (tab.pinnedURL ?? tab.url ?? tab.pendingURL ?? tab.lastAttemptedURL)?.absoluteString ?? "", "title": tab.displayTitle]
        }
        let cookies = await profile.dataStore.httpCookieStore.allCookies()
        return [
            "name": profile.name, "default": profile.id == Profile.defaultID,
            "essentials": profile.essentials.map(tab),
            "spaces": manager.spaces.filter { $0.profileID == profile.id }.map { space in
                ["name": space.name, "pinned": tree(space.pinnedEntries, in: space), "today": tree(space.todayEntries, in: space)]
                    as [String: Any]
            },
            "history": profile.history.entries.map {
                [
                    "url": $0.url.absoluteString, "title": $0.title, "visits": $0.visitCount, "typed": $0.typedCount,
                    "last": iso.string(from: $0.lastVisited),
                ] as [String: Any]
            },
            "archive": profile.archive.entries.map { "\($0)" },
            "cookies": cookies.map {
                [
                    "domain": $0.domain, "name": $0.name, "value": $0.value, "path": $0.path, "secure": $0.isSecure,
                    "httpOnly": $0.isHTTPOnly, "session": $0.isSessionOnly, "sameSite": $0.sameSitePolicy?.rawValue ?? "",
                    "expires": $0.expiresDate.map(iso.string) ?? "",
                ] as [String: Any]
            },
            "logins": PasswordStore.shared.logins(in: profile.id).map {
                ["origin": $0.origin, "username": $0.username, "password": PasswordStore.shared.password(for: $0) ?? "", "notes": $0.notes ?? ""]
            },
            "addresses": AutofillStore.shared.addresses(in: profile.id).map {
                ["name": $0.name, "organization": $0.organization, "street": $0.street, "city": $0.city, "region": $0.region,
                    "postalCode": $0.postalCode, "country": $0.country, "phone": $0.phone, "email": $0.email]
            },
            "permissions": profile.sitePermissions.records.mapValues { record in
                Dictionary(uniqueKeysWithValues: record.decisions.map { ($0.key.rawValue, $0.value.rawValue) })
            },
            "cards": AutofillStore.shared.cards(in: profile.id).map {
                ["nickname": $0.nickname, "holder": $0.holder, "expiry": "\($0.expiryMonth)/\($0.expiryYear)",
                    "number": AutofillStore.shared.number(for: $0) ?? ""]
            },
        ]
    }
}
#endif
