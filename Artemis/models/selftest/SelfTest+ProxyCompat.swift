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
    static func testProxyCompat() async {
        // --- the package patcher -----------------------------------------
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-compat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "SelfTest VPN", "version": "1.0",
            "background": ["service_worker": "bg.js"],
            "permissions": ["proxy", "storage"],
            "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"]]],
        ]
        try? JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("manifest.json"))
        try? "console.log('bg')".write(
            to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>".write(
            to: root.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)

        record("compat: patcher recognises a proxy manifest",
            ExtensionCompat.needsProxyBridge(manifest: manifest)
                && !ExtensionCompat.needsProxyBridge(manifest: ["permissions": ["storage"]]))
        record("compat: shim applies to every extension, not just proxy ones",
            ExtensionCompat.needsShim(manifest: ["manifest_version": 3, "name": "plain"]))
        record("compat: patch applies", ExtensionCompat.patchIfNeeded(packageRoot: root))

        let patched = (try? Data(contentsOf: root.appendingPathComponent("manifest.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let background = patched["background"] as? [String: Any]
        record("compat: background becomes scripts with the shim first",
            (background?["scripts"] as? [String]) == ["__artemis/compat.js", "bg.js"]
                && background?["service_worker"] == nil)
        record("compat: content scripts get the content shim first",
            ((patched["content_scripts"] as? [[String: Any]])?.first?["js"] as? [String])
                == ["__artemis/compat-content.js", "cs.js"])
        record("compat: nativeMessaging permission added",
            ((patched["permissions"] as? [String]) ?? []).contains("nativeMessaging"))
        let patchedPackage = try? await WKWebExtension(resourceBaseURL: root)
        let patchedConsent = patchedPackage.map {
            InstalledExtension(id: "selftest-patched", source: .disk, webExtension: $0, profiles: [], isPinned: false)
                .consentLines
        } ?? []
        record("compat: the permissions the patch adds stay out of the install consent",
            patched[ExtensionCompat.addedPermissionsKey] as? [String] == ["nativeMessaging"]
                && !patchedConsent.isEmpty && !patchedConsent.contains("Communicate with native apps"),
            patchedConsent.joined(separator: "; "))
        if let forged = await throwawayContext(
            ["permissions": ["cookies"], ExtensionCompat.addedPermissionsKey: ["cookies"]])
        {
            record("compat: a package can't hide its own permissions behind the patch's",
                InstalledExtension(
                    id: "selftest-forged", source: .disk, webExtension: forged.webExtension, profiles: [], isPinned: false
                ).consentLines.contains("Read and change cookies"))
        }
        record("compat: shim file written",
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("__artemis/compat.js").path))
        let popup = (try? String(
            contentsOf: root.appendingPathComponent("popup.html"), encoding: .utf8)) ?? ""
        record("compat: popup html loads the shim", popup.contains("/__artemis/compat.js"))
        record("compat: re-patching is a no-op",
            !ExtensionCompat.patchIfNeeded(packageRoot: root))

        // a package can't reach a file outside itself: the non-ASCII script would take a BOM
        // through a link, and a worker climbing out with ".." would take the shim's import
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-outside-\(UUID().uuidString).js")
        defer { try? FileManager.default.removeItem(at: outside) }
        let outsideSource = "self.addEventListener(\"fetch\", () => {}); // café"
        try? outsideSource.write(to: outside, atomically: true, encoding: .utf8)
        let linkedID = "selftest-link-\(UUID().uuidString)"
        let linked = ExtensionInstaller.storageRoot.appendingPathComponent(linkedID, isDirectory: true)
        defer { ExtensionInstaller.removeStorage(forID: linkedID) }
        try? FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Linked", "version": "1"])
            .write(to: linked.appendingPathComponent("manifest.json"))
        try? FileManager.default.createSymbolicLink(
            at: linked.appendingPathComponent("data.js"), withDestinationURL: outside)
        let linkRefused = await ExtensionCompat.prepare(storedID: linkedID) == nil
        record("compat: a package holding a link is refused before the patch writes through it",
            linkRefused && (try? String(contentsOf: outside, encoding: .utf8)) == outsideSource)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Climber", "version": "1",
            "background": ["service_worker": "../\(outside.lastPathComponent)"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        ExtensionCompat.patchIfNeeded(packageRoot: root)
        record("compat: a manifest path climbing out of the package is left alone",
            (try? String(contentsOf: outside, encoding: .utf8)) == outsideSource)
        let emptyOutside = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-empty-\(UUID().uuidString).js")
        defer { try? FileManager.default.removeItem(at: emptyOutside) }
        try? Data().write(to: emptyOutside)
        try? "importScripts(\"%2e%2e/\(emptyOutside.lastPathComponent)\")".write(
            to: root.appendingPathComponent("climb.js"), atomically: true, encoding: .utf8)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Prober", "version": "1", "background": ["service_worker": "climb.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        ExtensionCompat.patchIfNeeded(packageRoot: root)
        let probed = (try? Data(contentsOf: root.appendingPathComponent("manifest.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["artemis_inert_imports"]
            as? [String: Bool] ?? [:]
        record("compat: an import climbing out of the package reads as missing, whatever is there",
            !probed.isEmpty && !probed.values.contains(true), "\(probed)")
        let newerBuild = #"""
            [{"id": "a", "source": "future", "isEnabled": true, "isPinned": false},
             {"id": "b", "source": "chrome", "isEnabled": false, "isPinned": true}]
            """#
        record("extensions: a stored record with a source this build doesn't know fails none of them",
            (try? JSONDecoder().decode([ExtensionRecord].self, from: Data(newerBuild.utf8)))?.map(\.source)
                == [.disk, .chrome])

        // --- chrome ProxyConfig → native ProxyConfiguration ---------------
        let chromeValue: [String: Any] = [
            "mode": "fixed_servers",
            "rules": [
                "singleProxy": ["scheme": "https", "host": "nl-ams.proxy.test", "port": 443],
                "bypassList": ["*.local.test", "plain.test:8080", "10.0.0.0/8", "<local>"],
            ],
        ]
        let built = ExtensionProxyBridge.build(from: chromeValue, credentials: ("u", "p"))
        record("compat: https proxy maps to TLS CONNECT",
            built?.kind == "https-connect" && built?.host == "nl-ams.proxy.test"
                && built?.port == 443)
        record("compat: credentials applied", built?.hasCredentials == true)
        record("compat: bypassList converts to host suffixes",
            built?.excludedDomains == ["local.test", "plain.test"])
        record("compat: socks4 is refused",
            ExtensionProxyBridge.build(
                from: ["mode": "fixed_servers",
                       "rules": ["singleProxy": ["scheme": "socks4", "host": "h"]]],
                credentials: nil) == nil)

        // --- live application to the data stores ---------------------------
        let bridge = ExtensionProxyBridge.shared
        _ = await bridge.handle(["artemisCompat": "setting.set", "name": "proxy", "value": chromeValue], from: "selftest", in: Profile.defaultID)
        record("compat: proxy lands on the shared data store",
            WKWebsiteDataStore.default().proxyConfigurations.count == 1
                && bridge.activeProxy(in: Profile.defaultID)?.kind == "https-connect")
        let echoed = await bridge.handle(["artemisCompat": "setting.get", "name": "proxy"], from: "selftest", in: Profile.defaultID)
        record("compat: settings.get echoes the config back",
            ((echoed["value"] as? [String: Any])?["mode"] as? String) == "fixed_servers"
                && (echoed["levelOfControl"] as? String) == "controlled_by_this_extension")
        // credentials + persistence: a VPN that forgets its proxy on relaunch
        // comes back up unproxied while its UI still claims protection
        _ = await bridge.handle([
            "artemisCompat": "proxy.credentials", "username": "probeuser", "password": "probepass",
        ], from: "selftest", in: Profile.defaultID)
        record("compat: credentials attach to the live config",
            bridge.activeProxy(in: Profile.defaultID)?.hasCredentials == true)
        record("compat: proxy state is written for the next launch",
            FileManager.default.fileExists(
                atPath: AppStorageLocation.file("proxy-state.json").path))
        bridge.forgetForTesting(in: Profile.defaultID)
        // a test run keeps no proxy credentials, so a restore comes back without them
        record("compat: restore brings the proxy back",
            {
                bridge.restorePersisted()
                return bridge.activeProxy(in: Profile.defaultID)?.host == "nl-ams.proxy.test"
                    && bridge.activeProxy(in: Profile.defaultID)?.hasCredentials == false
                    && WKWebsiteDataStore.default().proxyConfigurations.count == 1
            }())
        _ = await bridge.handle([
            "artemisCompat": "proxy.credentials", "username": "probeuser", "password": "probepass",
        ], from: "selftest", in: Profile.defaultID)

        // a server switch arrives as clear-then-set; obeying the clear
        // immediately drops to a direct connection and leaks the real IP while
        // the VPN's UI still says "connected" — the switch must be seamless
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: Profile.defaultID)
        _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: "selftest", in: Profile.defaultID)
        record(
            "compat: a clear doesn't drop straight to a direct connection",
            bridge.activeProxy(in: Profile.defaultID) != nil
                && WKWebsiteDataStore.default().proxyConfigurations.count == 1)
        var switched = chromeValue
        switched["rules"] = [
            "singleProxy": ["scheme": "https", "host": "au-syd.proxy.test", "port": 443]
        ]
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": switched,
        ], from: "selftest", in: Profile.defaultID)
        record(
            "compat: switching servers swaps straight over, never via direct",
            bridge.activeProxy(in: Profile.defaultID)?.host == "au-syd.proxy.test"
                && WKWebsiteDataStore.default().proxyConfigurations.count == 1)

        _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: "selftest", in: Profile.defaultID)
        bridge.finishPendingClearForTesting(in: Profile.defaultID)
        // reconnecting after a disconnect must not open a window where the
        // proxy is live but unauthenticated — that is when the system asks the
        // user for a proxy password they don't have
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: Profile.defaultID)
        record(
            "compat: reconnecting still has credentials (no password prompt)",
            bridge.activeProxy(in: Profile.defaultID)?.hasCredentials == true)
        _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: "selftest", in: Profile.defaultID)
        bridge.finishPendingClearForTesting(in: Profile.defaultID)
        record("compat: clear removes the proxy",
            WKWebsiteDataStore.default().proxyConfigurations.isEmpty
                && bridge.activeProxy(in: Profile.defaultID) == nil)
        record("compat: clearing forgets the persisted state too",
            !FileManager.default.fileExists(
                atPath: AppStorageLocation.file("proxy-state.json").path))
        // the extension that set it is removed or disabled: Chrome reverts the setting
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: Profile.defaultID)
        bridge.release(owner: "someone-else", in: Profile.defaultID)
        let keptForOwner = bridge.activeProxy(in: Profile.defaultID) != nil
        bridge.release(owner: "selftest", in: Profile.defaultID)
        record("compat: a proxy goes with the extension that set it",
            keptForOwner && bridge.activeProxy(in: Profile.defaultID) == nil
                && WKWebsiteDataStore.default().proxyConfigurations.isEmpty
                && !FileManager.default.fileExists(atPath: AppStorageLocation.file("proxy-state.json").path))
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: Profile.defaultID)
        record("compat: a released proxy's credentials go with it",
            bridge.activeProxy(in: Profile.defaultID)?.hasCredentials == false)
        _ = await bridge.handle([
            "artemisCompat": "proxy.credentials", "username": "probeuser", "password": "probepass",
        ], from: "selftest", in: Profile.defaultID)
        let challenge = { (host: String, port: Int) in
            bridge.proxyChallengeAnswer(
                URLProtectionSpace(
                    proxyHost: host, port: port, type: NSURLProtectionSpaceHTTPSProxy, realm: nil,
                    authenticationMethod: NSURLAuthenticationMethodHTTPBasic),
                in: Profile.defaultID)
        }
        let ownProxy = challenge("NL-AMS.proxy.test", 443)
        let strangerProxy = challenge("wpad.example", 8080)
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "someone-else", in: Profile.defaultID)
        let takenOver = challenge("nl-ams.proxy.test", 443)
        record("compat: proxy credentials answer only the active proxy of the extension that gave them",
            ownProxy?.credential?.user == "probeuser" && strangerProxy == nil
                && bridge.activeProxy(in: Profile.defaultID)?.hasCredentials == false
                && takenOver?.disposition == .cancelAuthenticationChallenge && takenOver?.credential == nil)
        bridge.release(owner: "someone-else", in: Profile.defaultID)

        // Chrome reverts only the caller's own setting, and tells the others it isn't theirs
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: Profile.defaultID)
        _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: "someone-else", in: Profile.defaultID)
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": ["mode": "direct"],
        ], from: "someone-else", in: Profile.defaultID)
        bridge.finishPendingClearForTesting(in: Profile.defaultID)
        let othersView = await bridge.handle(
            ["artemisCompat": "setting.get", "name": "proxy"], from: "someone-else", in: Profile.defaultID)
        record("compat: another extension can't take the proxy off, and reads it as not its own",
            bridge.activeProxy(in: Profile.defaultID) != nil
                && othersView["levelOfControl"] as? String == "controlled_by_other_extensions",
            othersView["levelOfControl"].map { "\($0)" } ?? "nil")
        bridge.release(owner: "selftest", in: Profile.defaultID)

        // a VPN applies only to the profile it is enabled in; the others stay direct
        let elsewhere = UUID(uuidString: "5E1F7E57-0000-4000-8000-00000000BEEF")!
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
        ], from: "selftest", in: elsewhere)
        let onlyThere = bridge.activeProxy(in: elsewhere) != nil
            && bridge.activeProxy(in: Profile.defaultID) == nil
            && WKWebsiteDataStore.default().proxyConfigurations.isEmpty
            && ProfileStore.dataStore(for: elsewhere).proxyConfigurations.count == 1
        bridge.release(owner: "selftest", in: elsewhere)
        record("compat: a proxy stays in the profile that set it",
            onlyThere && ProfileStore.dataStore(for: elsewhere).proxyConfigurations.isEmpty)
        // a profile without a controller keeps its restored proxy until one comes up without the owner;
        // a controller made before rehydration finishes is checked only when it does
        for _ in 0..<100 where !ExtensionManager.shared.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        if ExtensionManager.shared.hasRehydrated {
            _ = await bridge.handle([
                "artemisCompat": "setting.set", "name": "proxy", "value": chromeValue,
            ], from: "selftest", in: elsewhere)
            let heldWithoutController = WebExtensionRuntime.controllers[elsewhere] == nil
                && bridge.activeProxy(in: elsewhere) != nil
            _ = WebExtensionRuntime.controller(for: elsewhere)
            record("compat: a proxy goes when its profile's controller starts without the extension that set it",
                heldWithoutController && bridge.activeProxy(in: elsewhere) == nil)
            _ = WebExtensionRuntime.remove(elsewhere)
            bridge.release(owner: "selftest", in: elsewhere)
        } else {
            note("compat: skipped the controller-start release — stored extensions were still rehydrating after 10 s")
        }

        // the compat channel answers a type only for a caller Chrome would let make it
        let gate = ExtensionAPIBridge.shared
        if let bare = await throwawayContext(
                ["permissions": ["storage"], "optional_permissions": ["proxy", "history", "downloads"]]),
            let vpn = await throwawayContext([
                "permissions": ["proxy", "browsingData", "clipboardRead", "downloads", "notifications", "gcm"],
                "host_permissions": ["https://granted.example/*"],
            ]),
            let granted = try? WKWebExtension.MatchPattern(string: "https://granted.example/*")
        {
            vpn.setPermissionStatus(.grantedExplicitly, for: granted)
            let set: [String: Any] = ["artemisCompat": "setting.set", "name": "proxy", "value": chromeValue]
            let refusedSet = await gate.handle(set, for: bare)
            let passedSet = await gate.handle(set, for: vpn)
            record("bridge gate: only a proxy-declaring extension reaches the proxy",
                refusedSet?.isEmpty == true && passedSet == nil && bridge.activeProxy(in: Profile.defaultID) == nil)
            let refusedFetch = await gate.handle(
                ["artemisCompat": "fetch.perform", "url": "https://elsewhere.example/feed"], for: vpn)
            let passedFetch = await gate.handle(
                ["artemisCompat": "fetch.needsBridge", "url": "https://granted.example/feed"], for: vpn)
            record("bridge gate: a credentialed fetch needs host access to its url",
                refusedFetch?.isEmpty == true && passedFetch == nil)
            let feed = URL(string: "https://granted.example/feed")!
            let task = URLSession.shared.dataTask(with: feed)
            let redirected = { (target: String, redirects: BridgedFetchRedirects) async -> URLRequest? in
                var next = URLRequest(url: URL(string: target)!)
                next.setValue("session=1", forHTTPHeaderField: "Cookie")
                let moved = HTTPURLResponse(url: feed, statusCode: 302, httpVersion: nil, headerFields: nil)!
                return await withCheckedContinuation { continuation in
                    redirects.urlSession(
                        .shared, task: task, willPerformHTTPRedirection: moved, newRequest: next
                    ) { continuation.resume(returning: $0) }
                }
            }
            // an extension's fetch builds its delegate this way, over a context that reaches every target here
            var cookiesKept: [String?] = []
            if let reachAll = await throwawayContext(["host_permissions": ["*://*.example/*"]]),
                let every = try? WKWebExtension.MatchPattern(string: "*://*.example/*")
            {
                reachAll.setPermissionStatus(.grantedExplicitly, for: every)
                for target in ["https://granted.example/next", "https://elsewhere.example/", "http://granted.example/next"] {
                    let moved = await redirected(target, BridgedFetchRedirects { reachAll.hasAccess(to: $0) })
                    cookiesKept.append(moved == nil ? "cancelled" : moved?.value(forHTTPHeaderField: "Cookie"))
                }
            }
            record("bridge gate: a bridged fetch's cookies never follow a redirect off their origin",
                cookiesKept == ["session=1", nil, nil], "\(cookiesKept)")
            let gated = BridgedFetchRedirects { vpn.hasAccess(to: $0) }
            let toGranted = await redirected("https://granted.example/next", gated)
            let liveAfterGranted = task.state == .suspended
            let toLAN = await redirected("http://192.168.1.1/", gated)
            let endedAfterLAN = task.state != .suspended
            let toLocalhost = await redirected("http://localhost:8080/admin", gated)
            task.cancel()
            record("bridge gate: a bridged fetch follows a redirect only to a url the extension can access",
                toGranted?.url?.host() == "granted.example" && toLAN == nil && toLocalhost == nil
                    && liveAfterGranted && endedAfterLAN)
            let refusedDownload = await gate.handle(
                ["artemisCompat": "downloads.download", "url": "https://granted.example/file"], for: bare)
            record("bridge gate: a bridged namespace needs its permission, and an optional one isn't granted",
                refusedDownload?.isEmpty == true && !ExtensionData.declares("history", bare)
                    && ExtensionData.declares("browsingData", vpn))
            let name = "selftest-quarantine-\(UUID().uuidString).txt"
            let saved = await gate.handle([
                "artemisCompat": "downloads.download", "filename": name,
                "bytesBase64": Data("probe".utf8).base64EncodedString(),
            ], for: vpn)
            let written = DownloadManager.defaultFolder.appendingPathComponent(name)
            let quarantine = (try? written.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties
            try? FileManager.default.removeItem(at: written)
            record("bridge: an extension's download is quarantined as a web download is",
                saved?["ok"] as? Bool == true
                    && quarantine?[kLSQuarantineAgentNameKey as String] as? String == "Artemis",
                "\(saved.map { "\($0)" } ?? "nil") \(quarantine.map { "\($0)" } ?? "no quarantine")")
            let unnamed = DownloadManager.defaultFolder.appendingPathComponent("download")
            try? FileManager.default.removeItem(at: unnamed)
            _ = await gate.handle([
                "artemisCompat": "downloads.download", "filename": "/..",
                "bytesBase64": Data("probe".utf8).base64EncodedString(),
            ], for: vpn)
            record("bridge: an extension's download named .. is saved inside Downloads under the stock name",
                FileManager.default.fileExists(atPath: unnamed.path))
            try? FileManager.default.removeItem(at: unnamed)
            let consent = InstalledExtension(
                id: "selftest-consent", source: .disk, webExtension: vpn.webExtension, profiles: [], isPinned: false
            ).consentLines
            record("bridge gate: the install consent names the bridged permissions WebKit drops, and only those",
                ["Delete your browsing data", "Read what you copy", "Route your traffic through a proxy",
                 "Show notifications"].allSatisfy(consent.contains) && !consent.contains("gcm"),
                consent.joined(separator: "; "))
            let unverified = [ExtensionSource.disk, .chrome, .firefox, .catalog].map {
                InstalledExtension(
                    id: "selftest-consent", source: $0, webExtension: vpn.webExtension, profiles: [], isPinned: false
                ).consentCaution.hasPrefix("Artemis could not verify")
            }
            record("bridge gate: the install consent calls every package Artemis did not download from a store unverified",
                unverified == [true, false, false, false], "\(unverified)")
        } else {
            record("bridge gate: throwaway contexts build", false)
        }

        // a search from an extension of a profile the window isn't in opens in front, in its profile
        if let manager = BrowserWindows.shared.browserScope,
            let searcher = await throwawayContext(["permissions": ["search"]])
        {
            let unspoken = await gate.handle(["artemisCompat": "tts.speak", "text": "a"], for: searcher)
            if let speaker = await throwawayContext(["permissions": ["tts"]]) {
                let end = await gate.handle(["artemisCompat": "tts.speak", "text": "a"], for: speaker)?["event"] as? String
                let voices = await gate.handle(["artemisCompat": "tts.voices"], for: speaker)?["voices"] as? [[String: Any]] ?? []
                record("bridge: tts speaks to its end for an extension declaring it, with the system's voices, and for no other",
                    end == "end" && !voices.isEmpty && unspoken?["event"] == nil,
                    "\(end ?? "nil"), \(voices.count) voices, undeclared \(String(describing: unspoken))")
            }
            let engines = await gate.handle(["artemisCompat": "search.engines"], for: searcher)?["engines"] as? [[String: Any]] ?? []
            record("bridge: search.get lists the engines, the profile's own marked the default",
                engines.count == SearchEngine.allCases.count
                    && engines.filter { $0["isDefault"] as? Bool == true }.compactMap { $0["name"] as? String }
                        == SearchEngine.allCases.filter { $0 == SearchEngine.current }.map(\.label),
                "\(engines.count) engines")
            let home = manager.currentSpace
            let work = manager.createProfile(name: "SelfTest Search", icon: "magnifyingglass")
            let away = manager.createSpace(
                name: "SelfTest Search", icon: "star", appearance: SpacePreset.all[1].appearance, profileID: work.id)
            let awaySelection = away.selectedTabID
            let before = Set(manager.spaces.flatMap(\.tabs).map(\.id))
            let reply = await gate.handle(
                ["artemisCompat": "search.query", "text": "artemis selftest", "disposition": "NEW_TAB"], for: searcher)
            let opened = manager.spaces.flatMap(\.tabs).filter { !before.contains($0.id) }
            record("bridge: a search from another profile's extension opens in front, in its profile",
                reply?["ok"] as? Bool == true && opened.count == 1 && manager.selectedTabID == opened.first?.id
                    && manager.currentSpace.profileID == Profile.defaultID && away.selectedTabID == awaySelection,
                "in \(manager.currentSpace.name), opened \(opened.count)")
            opened.forEach { manager.close($0) }
            manager.deleteSpace(away)
            manager.selectSpace(home)
            manager.deleteProfile(work)
        }

        if let writer = await throwawayContext([:]) {
            let bridge = ExtensionAPIBridge.shared
            for add in [Int.max, Int.max, -1, -1] {
                _ = await bridge.handle(["artemisCompat": "rules.writing", "add": add], for: writer)
            }
            record("bridge: rules.writing moves one step per message, whatever count an extension sends",
                !bridge.writesRules(writer))
        }

        // contentSettings: the permission types are the site's own Artemis permissions; the rest refuse a change
        if let settings = await throwawayContext(["permissions": ["contentSettings"]]) {
            let bridge = ExtensionAPIBridge.shared
            let site = "https://contentsettings.selftest.example"
            let ask = { (body: [String: Any]) in await bridge.handle(body, for: settings) ?? [:] }
            let set = await ask(["artemisCompat": "contentSettings.set", "type": "notifications",
                                 "primaryPattern": site + "/*", "setting": "block"])
            let stored = BrowserCore.shared.defaultProfile.sitePermissions.decision(for: site, .notifications, ephemeral: false)
            let read = await ask(["artemisCompat": "contentSettings.get", "type": "notifications", "primaryUrl": site + "/page"])
            let wide = await ask(["artemisCompat": "contentSettings.set", "type": "notifications",
                                  "primaryPattern": "https://*.selftest.example/*", "setting": "allow"])
            let script = await ask(["artemisCompat": "contentSettings.set", "type": "javascript",
                                    "primaryPattern": site + "/*", "setting": "block"])
            _ = await ask(["artemisCompat": "contentSettings.clear", "type": "notifications"])
            let cleared = await ask(["artemisCompat": "contentSettings.get", "type": "notifications", "primaryUrl": site + "/"])
            record("bridge: contentSettings reads and writes the site's own permission, and clear undoes it",
                set["ok"] as? Bool == true && stored == .deny && read["setting"] as? String == "block"
                    && cleared["setting"] as? String == "ask",
                "\(set) \(String(describing: stored)) \(read) \(cleared)")
            record("bridge: contentSettings refuses a wildcard site and a setting Artemis lacks",
                wide["ok"] as? Bool == false && script["ok"] as? Bool == false, "\(wide) \(script)")
            let peek = await ask(["artemisCompat": "contentSettings.get", "type": "notifications",
                                  "primaryUrl": site + "/", "incognito": true])
            let hide = await ask(["artemisCompat": "contentSettings.set", "type": "notifications",
                                  "primaryPattern": site + "/*", "setting": "allow", "scope": "incognito_session_only"])
            let hidden = BrowserCore.shared.defaultProfile.sitePermissions.decision(for: site, .notifications, ephemeral: true)
            settings.hasAccessToPrivateData = true
            let allowed = await ask(["artemisCompat": "contentSettings.set", "type": "notifications",
                                     "primaryPattern": site + "/*", "setting": "allow", "scope": "incognito_session_only"])
            BrowserCore.shared.defaultProfile.sitePermissions.forget(site, .notifications, ephemeral: true)
            record("bridge: contentSettings refuses incognito settings to an extension not allowed in incognito",
                peek["ok"] as? Bool == false && hide["ok"] as? Bool == false && hidden == nil
                    && allowed["ok"] as? Bool == true, "\(peek) \(hide) \(String(describing: hidden)) \(allowed)")
            let store = BrowserCore.shared.defaultProfile.sitePermissions
            let microphone = { () -> [PermissionDecision?] in
                [false, true].map { store.decision(for: site, .microphone, ephemeral: $0) }
            }
            let incognitoBlock: [String: Any] = [
                "artemisCompat": "contentSettings.set", "type": "microphone", "primaryPattern": site + "/*",
                "setting": "block", "scope": "incognito_session_only",
            ]
            let incognitoClear: [String: Any] = [
                "artemisCompat": "contentSettings.clear", "type": "microphone", "scope": "incognito_session_only",
            ]
            _ = await ask(["artemisCompat": "contentSettings.set", "type": "microphone",
                           "primaryPattern": site + "/*", "setting": "allow"])
            _ = await ask(incognitoBlock)
            let both = microphone()
            _ = await ask(incognitoClear)
            let regularLeft = microphone()
            _ = await ask(["artemisCompat": "contentSettings.clear", "type": "microphone"])
            let neither = microphone()
            record("bridge: contentSettings clear undoes its own scope and leaves the other",
                both == [.allow, .deny] && regularLeft == [.allow, nil] && neither == [nil, nil],
                "\(both) \(regularLeft) \(neither)")
            _ = await ask(incognitoBlock)
            let written = (UserDefaults.standard.dictionary(forKey: "extensionContentSettings") ?? [:]).keys
                .contains { $0.hasPrefix(settings.uniqueIdentifier + "|") && $0.hasSuffix("|microphone") }
            store.forget(site, .microphone, ephemeral: true)
            ExtensionAPIBridge.forgetIncognitoContentSettings()
            store.set(.allow, for: site, .microphone, ephemeral: true)
            _ = await ask(incognitoClear)
            let nextSession = store.decision(for: site, .microphone, ephemeral: true)
            store.forget(site, .microphone, ephemeral: true)
            record(
                "bridge: an incognito content setting is never written, and a later incognito's answers aren't its to clear",
                !written && nextSession == .allow, "written \(written), \(String(describing: nextSession))")
            _ = await ask(["artemisCompat": "contentSettings.set", "type": "camera",
                           "primaryPattern": site + "/*", "setting": "allow"])
            let granted = store.decision(for: site, .camera, ephemeral: false)
            let rulesKey = "extensionPageRules." + settings.uniqueIdentifier + "@" + Profile.defaultID.uuidString
            UserDefaults.standard.set("[]", forKey: rulesKey)
            ExtensionManager.shared.remove(InstalledExtension(
                id: settings.uniqueIdentifier, source: .disk, webExtension: settings.webExtension, profiles: [], isPinned: false))
            let left = store.decision(for: site, .camera, ephemeral: false)
            store.forget(site, .camera)
            record("bridge: an uninstalled extension's site settings and page rules go with it",
                granted == .allow && left == nil && UserDefaults.standard.string(forKey: rulesKey) == nil,
                "\(String(describing: granted)) then \(String(describing: left))")
        }

        // --- the shim itself, in a real JS engine --------------------------
        let js = JSContext()!
        js.exceptionHandler = { _, e in note("compat shim JS exception: \(e?.toString() ?? "?")") }
        js.evaluateScript("""
            globalThis.nativeCalls = [];
            const event = () => { const fns = new Set(); return { addListener: (f) => fns.add(f),
                removeListener: (f) => fns.delete(f), fire: (...a) => fns.forEach((f) => f(...a)) }; };
            globalThis.tabsUpdated = event();
            globalThis.browser = globalThis.chrome = {
                runtime: { sendNativeMessage: (id, msg) => {
                    nativeCalls.push(msg);
                    return Promise.resolve({ ok: true });
                }, getURL: (path) => "chrome-extension://self/" + String(path).replace(/^\\//, ""), getManifest: () => ({
                    permissions: ["proxy", "privacy", "webNavigation", "idle", "notifications"] }) },
                i18n: { getMessage: (name) => { if (!name) throw new Error("empty"); return name; } },
                action: { setBadgeText: () => {} },
                tabs: { query: () => Promise.resolve([{ id: 1, url: "https://a.test/" }]),
                        onUpdated: tabsUpdated, onRemoved: event() },
                webNavigation: { onCommitted: Object.assign(event(), { addListener(f, filter) {
                    if (filter && !filter.url) throw new Error("missing required keys: 'url'");
                    committed.push(f);
                } }) },
                webRequest: { onAuthRequired: { addListener(){}, removeListener(){} }, onBeforeRequest: event() },
            };
            globalThis.committed = [];
            """)
        js.evaluateScript(ExtensionCompat.compatJS)
        record("compat: Chrome enums are readable off their namespace",
            js.evaluateScript("chrome.runtime.OnInstalledReason.INSTALL").toString() == "install"
                && js.evaluateScript("chrome.tabs.TabStatus.COMPLETE").toString() == "complete")
        record("compat: missing events are inert, present ones untouched",
            js.evaluateScript("typeof chrome.webNavigation.onCreatedNavigationTarget.addListener")
                .toString() == "function"
                && js.evaluateScript("typeof chrome.webNavigation.onCommitted.fire").toString()
                    == "function")
        let acrobatPolicy = "script-src 'self'; child-src 'self'; object-src 'self'; frame-src https://*.adobe.com"
        func pagePolicy(_ policy: String?, version: Int = 3) -> Bool {
            ExtensionCompat.pagePolicyHoldsScripts(["manifest_version": version, "content_security_policy":
                policy.map { ["extension_pages": $0] } ?? [:]])
        }
        record("compat: a site framed in an extension page keeps its CDN only where the page's own policy holds scripts",
            pagePolicy(acrobatPolicy) && pagePolicy("default-src 'self' 'wasm-unsafe-eval'")
                && !pagePolicy("script-src 'self' https://cdn.test") && !pagePolicy(nil)
                && !pagePolicy("object-src 'self'") && !pagePolicy(acrobatPolicy, version: 2))
        record("compat: a page policy admits outside scripts in no spelling of the directive",
            !pagePolicy("SCRIPT-SRC https://cdn.test; default-src 'self'")
                && !pagePolicy("script-src 'self'; script-src-elem https://cdn.test")
                && pagePolicy("Script-Src 'self'; script-src-elem 'self'"))
        let zoteroOffscreen = "default-src 'none'; script-src 'self'; frame-src 'self'; object-src 'none'"
        record("compat: a page policy's 'self' covers the package's sandbox pages, and nothing else is admitted",
            ExtensionCompat.admittingSandboxScheme(zoteroOffscreen)
                == "default-src 'none'; script-src 'self' artemis-sandbox:; frame-src 'self' artemis-sandbox:; object-src 'none'"
                && ExtensionCompat.admittingSandboxScheme("default-src 'self' https://a.test;")
                    == "default-src 'self' https://a.test artemis-sandbox:;"
                && ExtensionCompat.admittingSandboxScheme("default-src 'none'; img-src https://a.test")
                    == "default-src 'none'; img-src https://a.test")
        record("compat: a tab completing on an own-origin URL the package lacks reaches onBeforeRequest once",
            js.evaluateScript("""
                const ownLoads = [], pdf = { url: "chrome-extension://self/https://a.test/x.pdf" };
                chrome.webRequest.onBeforeRequest.addListener((d) => ownLoads.push(d.tabId + " " + d.type),
                    { urls: ["chrome-extension://self/http*"], types: ["main_frame"] });
                tabsUpdated.fire(7, { url: pdf.url, title: "x" }, pdf);
                tabsUpdated.fire(7, { status: "complete" }, pdf);
                tabsUpdated.fire(8, { status: "complete" }, { url: "chrome-extension://self/viewer.html" });
                ownLoads.join()
                """).toString() == "7 main_frame")
        record("compat: a webNavigation filter without url (Acrobat's {frameType}) registers unfiltered",
            js.evaluateScript("""
                chrome.webNavigation.onCommitted.addListener(() => {}, { frameType: "outermost_frame" });
                chrome.webNavigation.onCommitted.addListener(() => {}, { url: [{ schemes: ["https"] }] });
                committed.length
                """).toInt32() == 2)
        record("compat: i18n.getMessage(\"\") answers \"\" as Chrome does",
            js.evaluateScript("chrome.i18n.getMessage('')").toString() == ""
                && js.evaluateScript("chrome.i18n.getMessage('a')").toString() == "a")
        js.evaluateScript("""
            globalThis.navigations = [];
            chrome.webNavigation.onHistoryStateUpdated.addListener(
                (d) => navigations.push("history " + d.url), { url: [{ hostSuffix: "a.test" }] });
            chrome.webNavigation.onReferenceFragmentUpdated.addListener(
                (d) => navigations.push("fragment " + d.url));
            """)
        js.evaluateScript("""
            tabsUpdated.fire(1, { url: "https://a.test/next" }, { status: "complete" });
            tabsUpdated.fire(1, { url: "https://a.test/next#part" }, { status: "complete" });
            tabsUpdated.fire(1, { url: "https://b.test/", status: "loading" }, { status: "loading" });
            """)
        record("compat: same-document navigations reach webNavigation, filtered",
            js.evaluateScript("navigations.join('|')").toString()
                == "history https://a.test/next|fragment https://a.test/next#part")
        record("compat: content scripts get the core only",
            !ExtensionCompat.contentJS.contains("setting.set")
                && ExtensionCompat.contentJS.count * 3 < ExtensionCompat.compatJS.count)
        let framed = { (scheme: String, source: String) -> Bool in
            let frame = JSContext()!
            frame.evaluateScript("""
                globalThis.chrome = globalThis.browser = { runtime: { id: "x" } };
                globalThis.location = { protocol: "\(scheme):", href: "\(scheme)://b.test/", ancestorOrigins: ["https://a.test"] };
                """)
            frame.evaluateScript(source)
            return frame.evaluateScript("chrome.__artemisCompat === 1").toBool()
        }
        record("compat: a content script in a site's subframe gets the shim; an extension page framed in a site doesn't",
            framed("https", ExtensionCompat.contentJS) && !framed("webkit-extension", ExtensionCompat.compatJS))
        let settings = JSContext()!
        settings.evaluateScript("""
            globalThis.asked = [];
            globalThis.chrome = { runtime: { sendNativeMessage: (id, msg) => { asked.push(msg.artemisCompat + ":" + msg.type);
                return Promise.resolve({ setting: "block" }); },
                getManifest: () => ({ permissions: ["contentSettings"] }) } };
            """)
        settings.evaluateScript(ExtensionCompat.compatJS)
        settings.evaluateScript("""
            globalThis.read = [];
            chrome.contentSettings.javascript.get({ primaryUrl: "https://a.test/" }, (d) => read.push("js " + d.setting));
            chrome.contentSettings.camera.get({ primaryUrl: "https://a.test/" }).then((d) => read.push("camera " + d.setting));
            """)
        record("compat: contentSettings answers fixed types itself and asks native for site permissions",
            settings.evaluateScript("read.sort().join('|') + ' / ' + asked.filter((a) => a.startsWith('content')).join('|')")
                .toString() == "camera block|js allow / contentSettings.get:camera",
            settings.evaluateScript("read.join('|') + ' / ' + asked.join('|')").toString())
        let ports = JSContext()!
        ports.evaluateScript("""
            globalThis.setTimeout = (fn) => Promise.resolve().then(fn);
            globalThis.opened = [];
            const none = () => ({ addListener() {}, removeListener() {} });
            globalThis.chrome = { runtime: { onMessage: none(), onConnect: none(),
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }),
                connectNative: (id) => { opened.push(id); return { onMessage: none(), onDisconnect: none() }; },
                connect: () => { throw new Error("cross-extension messaging is not supported"); } } };
            """)
        ports.evaluateScript(ExtensionCompat.compatJS)
        ports.evaluateScript("""
            globalThis.seen = [];
            chrome.runtime.connectNative("com.example.host").onDisconnect.addListener(() => seen.push(chrome.runtime.lastError.message));
            chrome.runtime.connect("other").onDisconnect.addListener(() => seen.push(chrome.runtime.lastError.message));
            """)
        record("compat: a port that can't connect disconnects with Chrome's runtime.lastError",
            ports.evaluateScript("seen.join('|') + ' / ' + opened.length + ' ' + chrome.runtime.lastError").toString()
                == "Specified native messaging host not found.|Could not establish connection. Receiving end does not exist. / 0 undefined",
            ports.evaluateScript("seen.join('|') + ' / ' + opened.join()").toString())
        let relays = JSContext()!
        relays.evaluateScript("""
            const event = () => { const fns = []; return { addListener: (fn) => fns.push(fn), removeListener: (fn) => fns.splice(fns.indexOf(fn), 1),
                hasListener: (fn) => fns.includes(fn), fire: (...a) => fns.forEach((fn) => fn(...a)) }; };
            globalThis.native = [];
            const none = () => ({ addListener() {}, removeListener() {} });
            globalThis.chrome = { runtime: { onMessage: event(), onConnect: none(),
                sendNativeMessage: (id, m) => { native.push(m.text); return Promise.resolve({}); },
                getManifest: () => ({ permissions: [] }) } };
            """)
        relays.evaluateScript(ExtensionCompat.compatJS)
        relays.evaluateScript("""
            globalThis.heard = [];
            chrome.runtime.onMessage.addListener((m) => { heard.push(m.data ? m.data.kind : "relay"); });
            chrome.runtime.onMessage.fire({ __artemisCompatLog: { artemisCompat: "log", level: "error", text: "relayed-x" } }, {});
            chrome.runtime.onMessage.fire({ data: { kind: "app" } }, {});
            """)
        record("compat: a content script's relayed report reaches the app and none of the extension's listeners",
            relays.evaluateScript("heard.join() + ' / ' + native.includes('relayed-x')").toString() == "app / true",
            relays.evaluateScript("heard.join() + ' / ' + native.includes('relayed-x')").toString())
        let workerRelays = JSContext()!
        workerRelays.evaluateScript("""
            const event = () => { const fns = []; return { addListener: (fn) => fns.push(fn), removeListener: (fn) => fns.splice(fns.indexOf(fn), 1),
                hasListener: (fn) => fns.includes(fn), fire: (...a) => fns.map((fn) => fn(...a)) }; };
            globalThis.ServiceWorkerGlobalScope = class { static [Symbol.hasInstance]() { return true; } };
            globalThis.importScripts = () => {};
            globalThis.setTimeout = () => 0;
            globalThis.native = [];
            const none = () => ({ addListener() {}, removeListener() {} });
            globalThis.chrome = { runtime: { onMessage: event(), onConnect: none(),
                sendNativeMessage: (id, m) => { native.push(m.text); return Promise.resolve({}); },
                getManifest: () => ({ permissions: [] }) } };
            """)
        workerRelays.evaluateScript(ExtensionCompat.compatJS)
        workerRelays.evaluateScript("""
            globalThis.heard = [];
            const relayed = { __artemisCompatLog: { artemisCompat: "log", level: "error", text: "relayed-y" } };
            chrome.runtime.onMessage.fire(relayed, {});
            const listener = (m) => { heard.push(m.data ? m.data.kind : "relay"); };
            chrome.runtime.onMessage.addListener(listener);
            chrome.runtime.onMessage.fire(relayed, {});
            chrome.runtime.onMessage.fire({ data: { kind: "app" } }, {});
            heard.push(String(chrome.runtime.onMessage.hasListener(listener)));
            """)
        record("compat: in a service worker too, a relayed report reaches the app and none of the extension's listeners",
            workerRelays.evaluateScript("heard.join() + ' / ' + native.includes('relayed-y')").toString() == "app,true / true",
            workerRelays.evaluateScript("heard.join() + ' / ' + native.includes('relayed-y')").toString()
                + " " + (workerRelays.exception?.toString() ?? ""))
        let held = JSContext()!
        held.evaluateScript("""
            const event = () => { const fns = []; return { addListener: (fn) => fns.push(fn), removeListener() {}, fire: (...a) => fns.forEach((fn) => fn(...a)) }; };
            globalThis.posted = [];
            globalThis.real = { name: "service-controller", error: null, onMessage: event(), onDisconnect: event(),
                postMessage: (m) => posted.push(m), disconnect() {} };
            Object.defineProperty(real, "sender", { get: () => null, set() {}, enumerable: true });
            const none = () => ({ addListener() {}, removeListener() {} });
            globalThis.chrome = { runtime: { onMessage: none(), onConnect: none(), connect: () => real,
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            """)
        held.evaluateScript(ExtensionCompat.compatJS)
        held.evaluateScript("""
            globalThis.heard = [];
            globalThis.port = chrome.runtime.connect("x", { name: "service-controller" });
            port.sender = { url: "chrome-extension://x/popup.html" };
            port.onMessage.addListener((m, p) => heard.push(m + " " + (p === port) + " " + (p.sender && p.sender.url)));
            port.onDisconnect.addListener((p) => heard.push(p.error && p.error.message));
            port.postMessage("ask");
            real.onMessage.fire("reply", real);
            real.error = { message: "closed" };
            real.onDisconnect.fire(real);
            """)
        record("compat: a page's port keeps the sender the page gives it",
            held.evaluateScript("heard.join(' | ') + ' / ' + posted.join() + ' ' + port.name").toString()
                == "reply true chrome-extension://x/popup.html | closed / ask service-controller",
            held.evaluateScript("heard.join(' | ') + ' / ' + posted.join()").toString())
        held.evaluateScript("""
            globalThis.real = { name: "routed", error: null, onMessage: event(), onDisconnect: event(), postMessage() {}, disconnect() {} };
            globalThis.routed = [];
            const later = chrome.runtime.connect("x", { name: "routed" });
            const route = (m) => routed.push("route " + m);
            const hello = (m) => { routed.push("hello " + m); later.onMessage.removeListener(hello); later.onMessage.addListener(route); };
            later.onMessage.addListener(hello);
            real.onMessage.fire("one", real);
            real.onMessage.fire("two", real);
            """)
        record("compat: a port listener added while a message is delivered hears only later ones",
            held.evaluateScript("routed.join()").toString() == "hello one,route two",
            held.evaluateScript("routed.join()").toString())
        let ruled = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-rules-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ruled) }
        try? FileManager.default.createDirectory(at: ruled, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Ruled", "version": "1",
            "declarative_net_request": ["rule_resources": [["id": "r", "enabled": true, "path": "r.json"]]],
        ]).write(to: ruled.appendingPathComponent("manifest.json"))
        let shipped = try? JSONSerialization.data(withJSONObject: (1...3).map { id in
            ["id": id, "action": ["type": "block"], "condition": ["urlFilter": "||ads\(id).example"]]
        })
        try? shipped?.write(to: ruled.appendingPathComponent("r.json"))
        let ruleIDs = { () -> [Int] in
            ((try? Data(contentsOf: ruled.appendingPathComponent("r.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] ?? [])
                .compactMap { $0["id"] as? Int }
        }
        let ruleOff = ExtensionCompat.switchRules(of: "r", off: [2, 9], packageRoot: ruled)
        let afterOff = ruleIDs()
        ExtensionCompat.patchIfNeeded(packageRoot: ruled)
        let afterPatch = (ruleIDs(), ExtensionCompat.switchRules(of: "r", packageRoot: ruled))
        let ruleBack = ExtensionCompat.switchRules(of: "r", on: [2], packageRoot: ruled)
        record("compat: a single static rule switches off, stays off through a re-patch, and comes back whole",
            ruleOff == [2] && afterOff == [1, 3] && afterPatch.0 == [1, 3] && afterPatch.1 == [2] && ruleBack == []
                && ruleIDs() == [1, 2, 3] && ExtensionCompat.switchRules(of: "missing", off: [1], packageRoot: ruled) == nil
                && !FileManager.default.fileExists(atPath: ruled.appendingPathComponent("__artemis/dnr/r.whole.json").path),
            "\(String(describing: ruleOff)) \(afterOff) \(afterPatch) \(String(describing: ruleBack)) \(ruleIDs())")
        let crowded = ruled.appendingPathComponent("crowded", isDirectory: true)
        try? FileManager.default.createDirectory(at: crowded, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(
            at: ruled.appendingPathComponent("manifest.json"), to: crowded.appendingPathComponent("manifest.json"))
        try? JSONSerialization.data(withJSONObject: (1...40).map { id in
            ["id": id, "action": ["type": "block"], "condition": ["urlFilter": "||ads\(id).example"]]
        }).write(to: crowded.appendingPathComponent("r.json"))
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = ExtensionCompat.switchRules(of: "r", off: [index + 1], packageRoot: crowded)
        }
        let crowdedOff = ExtensionCompat.switchRules(of: "r", packageRoot: crowded)
        record("compat: static rules switched off at once all stay off",
            crowdedOff == Array(1...40), "\(crowdedOff?.count ?? -1) of 40 off")
        let own = JSContext()!
        own.evaluateScript("""
            globalThis.got = [];
            class Scripting { executeScript(d) { got.push(d.files.join()); return Promise.resolve([]); } }
            const off = new Set();
            globalThis.chrome = { scripting: new Scripting(),
                declarativeNetRequest: { getEnabledRulesets: () => Promise.resolve(["r"]),
                    updateEnabledRulesets: (o) => { got.push("recompiled " + o.enableRulesetIds); return Promise.resolve(); } },
                runtime: { getURL: (p) => "chrome-extension://x/" + p,
                    sendNativeMessage: (id, m) => {
                        if (m.artemisCompat !== "rules.static") return Promise.resolve({});
                        if (m.rulesetId !== "r") return Promise.resolve({ error: "No static ruleset has that id." });
                        (m.disableRuleIds || []).forEach((n) => off.add(n));
                        (m.enableRuleIds || []).forEach((n) => off.delete(n));
                        return Promise.resolve({ disabled: [...off] });
                    },
                    getManifest: () => ({ permissions: ["scripting", "declarativeNetRequest"] }) } };
            """)
        own.evaluateScript(ExtensionCompat.compatJS)
        own.evaluateScript("""
            chrome.scripting.executeScript({ target: { tabId: 1 }, files: ["chrome-extension://x/a.js", "b.js"] });
            const dnr = chrome.declarativeNetRequest;
            dnr.updateStaticRules({ rulesetId: "r", disableRuleIds: [1, 2], enableRuleIds: [2] })
                .then(() => dnr.getDisabledRuleIds({ rulesetId: "r" })).then((ids) => got.push("off " + ids))
                .then(() => dnr.updateStaticRules({ rulesetId: "none", disableRuleIds: [1] }))
                .catch(() => got.push("refused"));
            """)
        record("compat: own-URL script files run as paths; a static rule switched off recompiles its ruleset",
            own.evaluateScript("got.join('|')").toString() == "a.js,b.js|recompiled r|off 1|refused",
            own.evaluateScript("got.join('|')").toString())
        let capture = JSContext()!
        capture.evaluateScript("""
            globalThis.setTimeout = (fn) => Promise.resolve().then(fn);
            globalThis.sent = [];
            class AudioParam { constructor() { this.v = 1; } get value() { return this.v; } set value(v) { this.v = v; }
                setValueAtTime(v) { this.v = v; } }
            class AudioNode { connect(to) { return to; } }
            class GainNode extends AudioNode { constructor() { super(); this.gain = new AudioParam(); } }
            class BiquadFilterNode extends AudioNode {
                constructor() { super(); this.t = "lowpass"; this.frequency = new AudioParam(); this.Q = new AudioParam();
                    this.gain = new AudioParam(); }
                get type() { return this.t; } set type(t) { this.t = t; } }
            class AudioContext { createMediaStreamDestination() { return { stream: {} }; }
                createMediaStreamSource() { return new AudioNode(); } createGain() { return new GainNode(); }
                createBiquadFilter() { return new BiquadFilterNode(); } close() { return Promise.resolve(); } }
            Object.assign(globalThis, { AudioParam, AudioNode, GainNode, BiquadFilterNode, AudioContext,
                navigator: { mediaDevices: {} } });
            globalThis.chrome = {
                tabs: { get: (id) => Promise.resolve({ id, url: "https://v.test/", index: 2, title: "V" }),
                    query: () => Promise.resolve([{ id: 7 }]), onUpdated: { addListener() {} } },
                runtime: { getManifest: () => ({ permissions: ["tabCapture", "offscreen"] }),
                    sendNativeMessage: (id, m) => { if (m.artemisCompat === "tabCapture.apply") {
                        sent.push(JSON.stringify(m.chain) + "@" + m.tabId + " " + m.url); }
                        return Promise.resolve({ ok: true }); } } };
            """)
        capture.evaluateScript(ExtensionCompat.compatJS)
        capture.evaluateScript("""
            globalThis.context = new AudioContext();
            Promise.all([chrome.tabCapture.getMediaStreamId({ targetTabId: 5 }), chrome.tabCapture.getMediaStreamId()])
                .then(([id, active]) => { sent.push(active);
                    return navigator.mediaDevices.getUserMedia({ audio: { mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: id } } }); })
                .then((stream) => {
                    const source = context.createMediaStreamSource(stream), gain = context.createGain(), filter = context.createBiquadFilter();
                    filter.type = "peaking";
                    [source, gain, filter].reduce((from, to) => (from.connect(to), to)).connect({});
                    gain.gain.value = 2.5;
                    filter.gain.setValueAtTime(6, 0);
                });
            """)
        let replayed = capture.evaluateScript("sent.join('|')").toString() ?? ""
        capture.evaluateScript("context.close()")
        record("compat: a tab capture's gain and filter chain reaches native, and closing it clears the tab",
            replayed == #"artemis-tab:7|[{"kind":"gain","gain":2.5},{"kind":"filter","type":"peaking","frequency":1,"Q":1,"gain":6}]@5 https://v.test/"#
                && capture.evaluateScript("sent[sent.length - 1]").toString() == "[]@5 https://v.test/",
            capture.evaluateScript("sent.join('|')").toString())
        let plain = JSContext()!
        plain.evaluateScript("""
            globalThis.chrome = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ permissions: ["storage"],
                    optional_permissions: ["proxy", "privacy", "history", "downloads"] }) } };
            """)
        plain.evaluateScript(ExtensionCompat.compatJS)
        record("compat: proxy and privacy appear only when the manifest asks",
            plain.evaluateScript("typeof chrome.proxy").toString() == "undefined")
        record("compat: bridged namespaces appear only when the manifest requires them",
            ["chrome.privacy", "chrome.idle", "chrome.notifications", "chrome.offscreen", "chrome.identity",
             "chrome.sidePanel", "chrome.downloads", "chrome.search", "chrome.history"]
                .allSatisfy { plain.evaluateScript("typeof \($0)").toString() == "undefined" })
        let fills = JSContext()!
        fills.evaluateScript("""
            const event = () => { const fns = new Set(); const strict = (f) => {
                if (typeof f !== "function") throw new Error("a function is expected"); return f; };
                return { fns, addListener: (f) => fns.add(strict(f)), removeListener: (f) => fns.delete(strict(f)),
                    hasListener: (f) => fns.has(f) }; };
            const asked = [], enabled = [], committed = event(), out = {};
            const runtime = { onMessage: event(),
                sendNativeMessage: (id, m) => { asked.push(m.artemisCompat + (m.set ? "=" + m.set : m.url || ""));
                    return Promise.resolve({ language: "fr", cores: 8, model: "Apple M9" }); },
                sendMessage: (id, message, cb) => { runtime.lastError = { message: "Invalid call to runtime.sendMessage()."
                    + " The 'extensionID' value is invalid, because cross-extension messaging is not supported." };
                    cb(); runtime.lastError = undefined; },
                getManifest: () => ({ manifest_version: 3,
                    permissions: ["declarativeContent", "privacy", "system.cpu", "tabs", "webNavigation"] }) };
            globalThis.chrome = { runtime,
                tabs: { get: (id) => Promise.resolve({ id, url: "https://meet.test/x" }), onUpdated: event(),
                    query: () => Promise.resolve([{ id: 4, url: "https://meet.test/x" }, { id: 5, url: "https://other.test/" }]) },
                action: { enable: (id) => enabled.push("+" + id), disable: (id) => enabled.push("-" + id),
                    setIcon: (details) => { out.icon = Object.keys(details).join(); } },
                scripting: { registerContentScripts: (scripts) => { out.ported = scripts.map((s) => s.id + s.matches.length).join();
                    return Promise.resolve(); } },
                contextMenus: { update: (id, item) => item.parentId
                    ? Promise.reject(new Error("Parent menu item cannot be itself or another ancestor."))
                    : Promise.resolve(out.menu = id + Object.keys(item)) },
                webNavigation: { onCommitted: committed } };
            """)
        fills.evaluateScript(ExtensionCompat.compatJS)
        fills.evaluateScript("""
            chrome.runtime.onMessage.removeListener(undefined);
            chrome.runtime.onMessage.addListener(() => {});
            out.listeners = chrome.runtime.onMessage.hasListeners();
            chrome.runtime.sendMessage("another", {}, () => { out.elsewhere = chrome.runtime.lastError.message; });
            chrome.webNavigation.onCommitted.addListener((d) => { out.qualifiers = d.transitionType + d.transitionQualifiers.length; });
            committed.fns.forEach((fn) => fn({ tabId: 4, url: "https://meet.test/x" }));
            Object.defineProperty(chrome.runtime, Symbol.for("x"), { configurable: false, writable: false, value: 7 });
            out.frozen = chrome.runtime[Symbol.for("x")] + String(Symbol.for("x") in chrome.runtime);
            chrome.action.setIcon({ tabId: 4, path: { 16: "a.png" }, imageData: { 16: {} } });
            out.menu = "";
            chrome.contextMenus.update("c", { title: "t", parentId: "p" });
            chrome.scripting.registerContentScripts([{ id: "a", matches: ["https://a.test/*", "http://localhost:3000/*"] },
                { id: "b", matches: ["http://localhost:3000/*"] }]);
            chrome.privacy.network.networkPredictionEnabled.get({}, (setting) => { out.prediction = setting.levelOfControl; });
            chrome.tabs.detectLanguage(4, (language) => { out.language = language; });
            chrome.system.cpu.getInfo().then((cpu) => { out.cpu = cpu.numOfProcessors + cpu.archName; });
            const pages = chrome.declarativeContent;
            pages.onPageChanged.removeRules(undefined, () => pages.onPageChanged.addRules([{
                conditions: [new pages.PageStateMatcher({ pageUrl: { hostEquals: "meet.test" } })],
                actions: [new pages.ShowPageAction()] }], () => { out.shown = enabled.join(); }));
            """)
        let filled = fills.evaluateScript("JSON.stringify(out)").toString() ?? ""
        record("compat: Chrome's event, messaging, navigation, icon, menu, scripting, privacy, language, system and page-rule gaps are filled",
            filled == #"{"listeners":true,"elsewhere":"Could not establish connection. Receiving end does not exist.","#
                + #""qualifiers":"link0","frozen":"7true","icon":"tabId,imageData","menu":"ctitle","ported":"a1","prediction":"not_controllable","cpu":"8arm64","language":"fr","shown":"+4"}"#
                && fills.evaluateScript("asked.join(' ')").toString().contains(#""hostEquals":"meet.test""#),
            filled + " " + (fills.evaluateScript("asked.join(' ')").toString() ?? ""))
        // wasm-bindgen's glue and TypeScript's `using` helper, as Bitwarden 2026.11.1 runs them
        let disposal = """
            let freed = 0;
            class Handle { free() { freed++; } }
            Symbol.dispose && (Handle.prototype[Symbol.dispose] = Handle.prototype.free);
            const handle = new Handle(), dispose = handle[Symbol.dispose];
            if (typeof dispose !== "function") throw new TypeError("Object not disposable.");
            dispose.call(handle);
            [typeof Symbol.dispose, typeof Symbol.asyncDispose, freed].join(" ")
            """
        let disposed = [ExtensionCompat.compatJS, ExtensionCompat.contentJS].map { shim in
            let context = JSContext()!
            context.evaluateScript(#"globalThis.browser = globalThis.chrome = { runtime: { id: "x", getManifest: () => ({ manifest_version: 3, permissions: [] }) } };"#)
            context.evaluateScript(shim)
            return context.evaluateScript(disposal).toString() ?? ""
        }
        let site = JSContext()!
        site.evaluateScript(#"globalThis.location = { protocol: "https:" };"#)
        site.evaluateScript(ExtensionCompat.contentJS)
        let siteKept = site.evaluateScript(#"Symbol.dispose !== Symbol.for("Symbol.dispose")"#).toBool()
        record("compat: extension pages and content scripts have Symbol.dispose, which Bitwarden 2026.11.1 unlocks with; a web page's Symbol is left alone",
            disposed == ["symbol symbol 1", "symbol symbol 1"] && siteKept, disposed.joined(separator: ", ") + " site \(siteKept)")
        let thrown = JSContext()!
        thrown.evaluateScript("""
            globalThis.chrome = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ manifest_version: 3, permissions: [] }),
                sendMessage: () => { throw new Error("Invalid call to runtime.sendMessage(). The 'extensionID' value is invalid,"
                    + " because cross-extension messaging is not supported."); } } };
            """)
        thrown.evaluateScript(ExtensionCompat.compatJS)
        thrown.evaluateScript("""
            globalThis.told = [];
            chrome.runtime.sendMessage("another", {}, (...reply) => told.push(reply.length + " " + chrome.runtime.lastError?.message));
            told.push("sent");
            chrome.runtime.sendMessage("another", {}).catch((error) => told.push(error.message));
            """)
        let thrownTold = thrown.evaluateScript("told.join('|')").toString() ?? ""
        record("compat: a message to another extension WebKit throws on answers its callback later with lastError set, as in Chrome",
            thrownTold == "sent|0 Could not establish connection. Receiving end does not exist.|Could not establish connection. Receiving end does not exist.",
            thrownTold)
        let socketed = JSContext()!
        socketed.evaluateScript("""
            const event = () => { const fns = []; return { addListener: (f) => fns.push(f), fire: (m) => fns.forEach((f) => f(m)) }; };
            globalThis.posted = [];
            globalThis.wire = event();
            globalThis.EventTarget = class { dispatchEvent() {} };
            globalThis.Event = globalThis.CloseEvent = globalThis.MessageEvent =
                class { constructor(type, init) { Object.assign(this, init, { type }); } };
            globalThis.Blob = class {};
            globalThis.WebSocket = function () { throw new Error("WebKit's"); };
            globalThis.location = { protocol: "webkit-extension:", href: "webkit-extension://probe/worker.js" };
            globalThis.URL = function (url) {
                this.protocol = url.split("//")[0]; this.hash = ""; this.href = url; this.origin = url.split("/").slice(0, 3).join("/"); };
            globalThis.btoa = (binary) => "b64:" + binary;
            globalThis.importScripts = () => {};
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }),
                connectNative: () => ({ onMessage: wire, onDisconnect: event(), postMessage: (m) => posted.push(JSON.stringify(m)) }) } };
            """)
        socketed.evaluateScript(ExtensionCompat.compatJS)
        socketed.evaluateScript("""
            globalThis.heard = [];
            globalThis.socket = new WebSocket("wss://push.test/live", "v1");
            socket.onopen = () => { heard.push("open " + socket.readyState + socket.protocol); socket.send("hi"); socket.send(new Uint8Array([65]).buffer); };
            socket.onmessage = (e) => heard.push("message " + e.data);
            socket.onclose = (e) => heard.push("close " + e.code + e.wasClean + socket.readyState);
            wire.fire({ socket: "open", protocol: "v1" });
            """)
        socketed.evaluateScript("""
            wire.fire({ socket: "message", text: "yo" });
            socket.close(3001, "bye");
            wire.fire({ socket: "close", code: 3001, reason: "bye", clean: true });
            """)
        let socket = socketed.evaluateScript("heard.join() + ' ' + posted.join(' ')").toString() ?? ""
        record("compat: a service worker's WebSocket rides a native port, text and binary, to a clean close",
            socket == #"open 1v1,message yo,close 3001true3 {"event":"socket.open","url":"wss://push.test/live","protocols":["v1"]} "#
                + #"{"text":"hi"} {"base64":"b64:A"} {"close":{"code":3001,"reason":"bye"}}"#,
            socket)
        let redeclared = JSContext()!
        redeclared.evaluateScript("""
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            """)
        redeclared.evaluateScript(ExtensionCompat.compatJS)
        redeclared.evaluateScript("chrome = null;")
        redeclared.evaluateScript("const chrome = browser;")
        record("compat: a page's later script may declare its own `chrome`, though none can assign it",
            redeclared.exception == nil
                && redeclared.evaluateScript("chrome === browser && !!globalThis.chrome.runtime").toBool(),
            redeclared.exception?.toString() ?? "")
        let refilled = JSContext()!
        refilled.evaluateScript("""
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            globalThis.native = browser;
            """)
        refilled.evaluateScript(ExtensionCompat.compatJS)
        refilled.evaluateScript("'use strict'; globalThis.browser = new Proxy({}, {}); var browser = {};")
        let refused = refilled.evaluateScript("browser === native").toBool()
        refilled.evaluateScript("var browser = chrome || browser;")
        record("compat: a page's fill can't take `browser`, the global its events arrive through, beyond `browser = chrome`",
            refilled.exception == nil && refused && refilled.evaluateScript("browser === chrome && chrome !== native").toBool(),
            refilled.exception?.toString() ?? "refused \(refused)")
        // WebKit's page namespace, then one PageNamespaceGate already emptied
        let pageWorlds = ["{ runtime: {}, [Symbol.toStringTag]: 'WebPageNamespace' }", "{}"].map { namespace in
            let context = JSContext()!
            context.evaluateScript("globalThis.location = { protocol: 'https:' }; globalThis.browser = \(namespace);")
            context.evaluateScript(ExtensionCompat.contentJS)
            context.evaluateScript("var browser = 'page';")
            return context.evaluateScript("String(browser)").toString() ?? ""
        }
        record("compat: a main-world script leaves the web page's `browser` to the page, emptied or not",
            pageWorlds == ["page", "page"], "\(pageWorlds)")
        let pageChrome = JSContext()!
        pageChrome.evaluateScript("""
            globalThis.location = { protocol: 'https:' };
            globalThis.browser = { runtime: {}, [Symbol.toStringTag]: 'WebPageNamespace' };
            globalThis.chrome = globalThis.own = { app: { isInstalled: false } };
            """)
        pageChrome.evaluateScript(ExtensionCompat.contentJS)
        let ownChrome = pageChrome.evaluateScript("chrome === own").toBool()
        pageChrome.evaluateScript("chrome = { csi() {} };")
        record("compat: a main-world script leaves the web page's own `chrome` to the page, to read and to replace",
            ownChrome && pageChrome.evaluateScript("typeof chrome.csi").toString() == "function",
            "kept \(ownChrome), then \(pageChrome.evaluateScript("typeof chrome.csi").toString() ?? "?")")
        // the gate's emptied `browser`, then none at all
        let pageObjects = ["{}", "undefined"].map { browser in
            let context = JSContext()!
            context.evaluateScript("""
                globalThis.location = { protocol: 'https:' }; globalThis.browser = \(browser);
                globalThis.chrome = { app: {}, csi() {}, loadTimes() {} };
                """)
            context.evaluateScript(ExtensionCompat.contentJS)
            context.evaluateScript("globalThis.once = console.error;")
            context.evaluateScript(ExtensionCompat.contentJS)
            return context.evaluateScript("""
                [Object.getOwnPropertyNames(chrome).join(), chrome.csi.name,
                 typeof browser === 'object' ? Object.getOwnPropertyNames(browser).join() || 'empty' : typeof browser,
                 console.error === once].join(' ')
                """).toString() ?? ""
        }
        record("compat: a main-world script changes nothing on the page's own `chrome` or `browser`, and runs once per page",
            pageObjects == ["app,csi,loadTimes csi empty true", "app,csi,loadTimes csi undefined true"], "\(pageObjects)")
        let workerFill = JSContext()!
        workerFill.evaluateScript("""
            globalThis.importScripts = () => {};
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            globalThis.native = browser;
            """)
        workerFill.evaluateScript(ExtensionCompat.compatJS)
        workerFill.evaluateScript("var browser = chrome || browser;")
        record("compat: a worker's `browser = chrome` leaves `browser` native, the object its events arrive through",
            workerFill.exception == nil && workerFill.evaluateScript("browser === native && chrome !== native").toBool(),
            workerFill.exception?.toString() ?? workerFill.evaluateScript("String(browser === native)").toString())
        let idle = ["globalThis.importScripts = () => {};", ""].map { scope in
            let context = JSContext()!
            context.evaluateScript(scope + """
                globalThis.setTimeout = () => 0;
                globalThis.chrome = globalThis.browser = { runtime: {
                    sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
                """)
            context.evaluateScript(ExtensionCompat.compatJS)
            return context.evaluateScript("typeof requestIdleCallback").toString() ?? "nil"
        }
        record("compat: a worker has no requestIdleCallback, as in Chrome (Scribe binds it to `window`); a page has one",
            idle == ["undefined", "function"], idle.joined(separator: " "))
        let bridged = JSContext()!
        bridged.evaluateScript("""
            globalThis.ServiceWorkerGlobalScope = class { static [Symbol.hasInstance]() { return true; } };
            globalThis.WindowClient = class { get url() { throw new TypeError("Illegal invocation"); }
                focus() { throw new TypeError("Illegal invocation"); } };
            globalThis.BroadcastChannel = class { constructor() { globalThis.channel = this; } postMessage() {} };
            globalThis.MessageEvent = class { constructor(type, init) { this.type = type; this.data = init.data; } };
            globalThis.dispatchEvent = (event) => globalThis.onmessage(event);
            globalThis.clients = { matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) };
            globalThis.importScripts = () => {};
            globalThis.chrome = globalThis.browser = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getURL: (path) => "chrome-extension://x/" + path,
                getManifest: () => ({ background: { service_worker: "background.js" } }) } };
            """)
        bridged.evaluateScript(ExtensionCompat.compatJS)
        bridged.evaluateScript("""
            globalThis.onmessage = (event) => { globalThis.heard = [event.source instanceof WindowClient,
                "focus" in event.source, event.source.url, {} instanceof WindowClient].join(" "); };
            channel.onmessage({ data: { from: "p1", url: "chrome-extension://x/offscreen.html", data: {} } });
            """)
        let heard = bridged.evaluateScript("String(globalThis.heard)").toString() ?? ""
        record("compat: a page's message reaches the service worker from a WindowClient, with no method it can't serve",
            heard == "true false chrome-extension://x/offscreen.html false", heard + " " + (bridged.exception?.toString() ?? ""))
        let controlled = JSContext()!
        controlled.evaluateScript("""
            globalThis.ServiceWorker = class { get scriptURL() { throw new TypeError("Illegal invocation"); }
                set onstatechange(handler) { throw new TypeError("Illegal invocation"); } };
            globalThis.EventTarget = class { dispatchEvent() { return true; } addEventListener() {} };
            globalThis.BroadcastChannel = class { postMessage() {} };
            globalThis.MessageEvent = class {};
            globalThis.crypto = { randomUUID: () => "p1" };
            globalThis.location = { protocol: "chrome-extension:", href: "chrome-extension://x/offscreen.html" };
            globalThis.navigator = { serviceWorker: { controller: null } };
            globalThis.chrome = globalThis.browser = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getURL: (path) => "chrome-extension://x/" + path,
                getManifest: () => ({ background: { service_worker: "background.js" } }) } };
            """)
        controlled.evaluateScript(ExtensionCompat.compatJS)
        let worker = controlled.evaluateScript("""
            (() => { const w = navigator.serviceWorker.controller; w.onstatechange = null;
                return [w instanceof ServiceWorker, w.scriptURL, {} instanceof ServiceWorker].join(" "); })()
            """).toString() ?? ""
        record("compat: a page's worker is a ServiceWorker, as a page may check what answers it",
            worker == "true chrome-extension://x/background.js false", worker + " " + (controlled.exception?.toString() ?? ""))
        let loading = JSContext()!
        loading.evaluateScript("""
            globalThis.EventTarget = class { dispatchEvent() { return true; } addEventListener() {} };
            globalThis.BroadcastChannel = class { postMessage() {} };
            globalThis.MessageEvent = class {};
            globalThis.crypto = { randomUUID: () => "p1" };
            globalThis.location = { protocol: "chrome-extension:", href: "chrome-extension://x/popup.html" };
            globalThis.document = { readyState: "loading", addEventListener: (type, fn) => { globalThis.parsed = fn; } };
            globalThis.navigator = { serviceWorker: { controller: null, dispatchEvent: (e) => { globalThis.changed = e.type; } } };
            globalThis.chrome = globalThis.browser = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getURL: (path) => "chrome-extension://x/" + path,
                getManifest: () => ({ background: { service_worker: "background.js" } }) } };
            """)
        loading.evaluateScript(ExtensionCompat.compatJS)
        let claimed = loading.evaluateScript("""
            (() => { const before = navigator.serviceWorker.controller; parsed();
                return [before, typeof navigator.serviceWorker.controller.postMessage, globalThis.changed].join(" "); })()
            """).toString() ?? ""
        record("compat: an extension page loads uncontrolled and its worker takes it once parsed, unannounced",
            claimed == " function ", claimed + " " + (loading.exception?.toString() ?? ""))
        let badged = JSContext()!
        badged.evaluateScript("""
            globalThis.got = [];
            globalThis.chrome = { action: { setBadgeText: (d) => { got.push(JSON.stringify(d)); return Promise.resolve(); } },
                runtime: { sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            """)
        badged.evaluateScript(ExtensionCompat.compatJS)
        badged.evaluateScript("chrome.action.setBadgeText({ text: 'a', tabId: null }); chrome.action.setBadgeText({ text: 'b', tabId: 4 });")
        record("compat: an action call with a null tabId goes through as one with none",
            badged.evaluateScript("got.join('|')").toString() == #"{"text":"a"}|{"text":"b","tabId":4}"#,
            badged.evaluateScript("got.join('|')").toString())
        let scuttled = JSContext()!
        scuttled.evaluateScript("""
            globalThis.chrome = globalThis.browser = globalThis.native = { runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            globalThis.importScripts = () => {};
            """)
        scuttled.evaluateScript(ExtensionCompat.compatJS)
        record("compat: a worker replacing or scuttling its globals leaves `browser` WebKit's for delivery",
            scuttled.evaluateScript("""
                globalThis.browser = new Proxy({}, { get: () => undefined });
                for (const name of ["browser", "chrome"]) {
                    try { Object.defineProperty(globalThis, name, { get() { throw new Error("scuttled"); } }); } catch (e) {}
                }
                browser === native && typeof chrome.runtime.getManifest === "function"
                """).toBool())
        record("compat: a worker's fill redefining `browser` returns without throwing; other properties still define",
            scuttled.evaluateScript("""
                Object.defineProperty(globalThis, "browser", { value: {}, configurable: true, writable: true }) === globalThis
                    && Reflect.defineProperty(globalThis, "chrome", { value: {} }) && browser === native
                    && Object.defineProperty({}, "browser", { value: 4 }).browser === 4
                """).toBool())
        let alarmed = JSContext()!
        alarmed.evaluateScript("""
            globalThis.chrome = globalThis.browser = { alarms: { create: () => {}, get: (name) => Promise.resolve(name === "set" ? { name } : null) },
                runtime: { sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({ permissions: [] }) } };
            globalThis.seen = [];
            """)
        alarmed.evaluateScript(ExtensionCompat.compatJS)
        alarmed.evaluateScript("""
            chrome.alarms.get("unset").then((alarm) => seen.push(typeof alarm));
            chrome.alarms.get("set", (alarm) => seen.push(alarm.name));
            chrome.alarms.get("unset", (alarm) => seen.push(typeof alarm));
            """)
        let contained = JSContext()!
        contained.evaluateScript("""
            globalThis.navigator = { userAgent: "probe" };
            globalThis.chrome = globalThis.browser = {
                tabs: { query: () => Promise.resolve([{ id: 1 }, { id: 2, incognito: true }]), get: (id) => Promise.resolve({ id }) },
                runtime: { sendNativeMessage: () => Promise.resolve({}),
                    getManifest: () => ({ permissions: [], browser_specific_settings: { gecko: { id: "a@b" } } }) } };
            globalThis.seen = [];
            """)
        contained.evaluateScript(ExtensionCompat.compatJS)
        contained.evaluateScript("""
            browser.tabs.query({}).then((tabs) => seen.push(...tabs.map((tab) => tab.cookieStoreId)));
            browser.tabs.get(3, (tab) => seen.push(tab.id + tab.cookieStoreId));
            """)
        record("compat: a Firefox build's tabs name their cookie store",
            contained.evaluateScript("seen.join(' ')").toString() == "firefox-default firefox-private 3firefox-default",
            contained.evaluateScript("seen.join(' ')").toString())
        let spoken = JSContext()!
        spoken.evaluateScript("""
            globalThis.sent = [];
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: (id, message) => { sent.push(message); return Promise.resolve({ event: "end", voices: [{ voiceName: "A" }] }); },
                getManifest: () => ({ permissions: ["tts"] }) } };
            globalThis.importScripts = () => {};
            globalThis.heard = [];
            """)
        spoken.evaluateScript(ExtensionCompat.compatJS)
        spoken.evaluateScript("""
            chrome.tts.speak("hello", { rate: 2, onEvent: (event) => heard.push(event.type + event.charIndex) });
            chrome.tts.getVoices((voices) => heard.push(voices[0].voiceName));
            """)
        let said = spoken.evaluateScript("JSON.stringify(sent.find((each) => each.artemisCompat === 'tts.speak'))").toString() ?? ""
        record("compat: a worker's tts.speak goes native with only the options given, and reports start then end",
            spoken.evaluateScript("heard.join(' ')").toString() == "start0 end5 A"
                && said == #"{"artemisCompat":"tts.speak","text":"hello","enqueue":false,"rate":2}"#,
            "\(spoken.evaluateScript("heard.join(' ')").toString() ?? "") \(said)")
        let jarred = JSContext()!
        jarred.evaluateScript("""
            globalThis.asked = [];
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ browser_specific_settings: { gecko: { id: "a@b" } } }) },
                cookies: {
                    getAllCookieStores: () => Promise.resolve([{ id: "persistent-1", incognito: false, tabIds: [1] }]),
                    getAll: (details) => { asked.push(details.storeId); return Promise.resolve([{ name: "a", storeId: "persistent-1" }]); },
                    get: () => Promise.resolve(null), set: () => Promise.resolve(null), remove: () => Promise.resolve(null) } };
            globalThis.importScripts = () => {};
            globalThis.jar = [];
            """)
        jarred.evaluateScript(ExtensionCompat.compatJS)
        jarred.evaluateScript("""
            browser.cookies.getAll({ storeId: "firefox-default" }).then((found) => jar.push(found[0].storeId));
            browser.cookies.getAllCookieStores().then((stores) => jar.push(stores[0].id));
            browser.cookies.getAll({ storeId: "firefox-private" }).then(() => jar.push("found"), () => jar.push("none"));
            browser.cookies.get({ name: "a", url: "https://a.example" }).then((found) => jar.push(String(found)));
            """)
        record("compat: a Firefox build's cookie stores go by Firefox's names, in and out",
            jarred.evaluateScript("jar.slice().sort().join(' ') + ' asked ' + asked.join()").toString()
                == "firefox-default firefox-default none null asked persistent-1",
            jarred.evaluateScript("jar.join(' ') + ' asked ' + asked.join()").toString() ?? "")
        let twoJars = JSContext()!
        twoJars.evaluateScript("""
            globalThis.asked = [];
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ browser_specific_settings: { gecko: { id: "a@b" } } }) },
                tabs: { query: () => Promise.resolve([{ id: 1 }, { id: 2, incognito: true }, { id: 3, incognito: true }]) },
                cookies: {
                    getAllCookieStores: () => Promise.resolve([{ id: "persistent-1", incognito: false, tabIds: [1] },
                        { id: "private-a", incognito: true, tabIds: [2] }, { id: "private-b", incognito: true, tabIds: [3] }]),
                    getAll: (details) => { asked.push(details.storeId); return Promise.resolve([{ name: "a", storeId: details.storeId }]); },
                    get: () => Promise.resolve(null), set: () => Promise.resolve(null), remove: () => Promise.resolve(null) } };
            globalThis.importScripts = () => {};
            globalThis.jars = {};
            """)
        twoJars.evaluateScript(ExtensionCompat.compatJS)
        twoJars.evaluateScript("""
            browser.cookies.getAllCookieStores().then((stores) => { jars.stores = stores.map((store) => store.id).join(); });
            browser.tabs.query({}).then((tabs) => { jars.tabs = tabs.map((tab) => tab.cookieStoreId).join(); });
            browser.cookies.getAll({ storeId: "firefox-private" }).then(() => { jars.merged = "found"; }, () => { jars.merged = "none"; });
            browser.cookies.getAll({ storeId: "private-b" }).then((found) => { jars.own = found[0].storeId; });
            """)
        let jarsSeen = twoJars.evaluateScript(
            "[jars.stores, jars.tabs, jars.merged, jars.own].join(' | ') + ' asked ' + asked.join()").toString() ?? ""
        record("compat: a Firefox build keeps each incognito window's cookie store apart",
            jarsSeen == "firefox-default,private-a,private-b | firefox-default,private-a,private-b | none | private-b asked private-b",
            jarsSeen)
        let lasting = JSContext()!
        lasting.evaluateScript("""
            globalThis.live = [{ id: "persistent-1", incognito: false, tabIds: [1] }, { id: "private-a", incognito: true, tabIds: [2] }];
            globalThis.chrome = globalThis.browser = { runtime: {
                sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ browser_specific_settings: { gecko: { id: "a@b" } } }) },
                cookies: { getAllCookieStores: () => Promise.resolve(live.slice()),
                    getAll: (details) => Promise.resolve([{ name: "a", storeId: details.storeId }]),
                    get: () => Promise.resolve(null), set: () => Promise.resolve(null), remove: () => Promise.resolve(null) } };
            globalThis.importScripts = () => {};
            globalThis.seen = [];
            globalThis.look = () => browser.cookies.getAllCookieStores().then((stores) => { seen.push(stores.map((store) => store.id).join()); });
            """)
        lasting.evaluateScript(ExtensionCompat.compatJS)
        lasting.evaluateScript("look()")
        lasting.evaluateScript("live.push({ id: 'private-b', incognito: true, tabIds: [3] }); look()")
        lasting.evaluateScript("live.splice(1, 1); look()")
        lasting.evaluateScript("browser.cookies.getAll({ storeId: 'firefox-private' }).then((found) => { seen.push(found[0].storeId); }, () => { seen.push('none'); })")
        let lasted = lasting.evaluateScript("seen.join(' | ')").toString() ?? ""
        record("compat: a Firefox incognito cookie store keeps its name while it lives, and no other takes it",
            lasted == "firefox-default,firefox-private | firefox-default,firefox-private,private-b | firefox-default,private-b | none",
            lasted)
        let levelled = JSContext()!
        levelled.evaluateScript("""
            globalThis.chrome = globalThis.browser = { storage: { session: {} }, runtime: {
                sendNativeMessage: () => Promise.resolve({}), getManifest: () => ({}) } };
            globalThis.importScripts = () => {};
            """)
        levelled.evaluateScript(ExtensionCompat.compatJS)
        record("compat: storage names its access levels",
            levelled.evaluateScript("chrome.storage.AccessLevel.TRUSTED_AND_UNTRUSTED_CONTEXTS + ' ' + chrome.storage.AccessLevel.TRUSTED_CONTEXTS")
                .toString() == "TRUSTED_AND_UNTRUSTED_CONTEXTS TRUSTED_CONTEXTS")
        record("compat: a Firefox MV2 policy admits WebAssembly, unless it already admits eval",
            ExtensionCompat.admittingWasm("script-src 'self'; object-src 'self';") == "script-src 'wasm-unsafe-eval' 'self'; object-src 'self';"
                && ExtensionCompat.admittingWasm(nil).contains("'wasm-unsafe-eval'")
                && ExtensionCompat.admittingWasm("script-src 'self' 'unsafe-eval'") == "script-src 'self' 'unsafe-eval'"
                && ExtensionCompat.admittingWasm("default-src 'self'") == "default-src 'self'")
        record("compat: an alarm that isn't set reads as undefined, to a promise or a callback",
            alarmed.evaluateScript("seen.join(' ')").toString() == "undefined set undefined",
            alarmed.evaluateScript("seen.join(' ')").toString())

        // a Firefox build's proxy fill and the background's relay for its content world
        let gecko = JSContext()!
        gecko.evaluateScript("""
            const event = () => { const fns = new Set(); return { addListener: (f) => fns.add(f),
                removeListener: (f) => fns.delete(f), fire: (...a) => fns.forEach((f) => f(...a)) }; };
            globalThis.nativeCalls = [];
            globalThis.navigator = { userAgent: "probe" };
            globalThis.chrome = {
                runtime: { onMessage: event(),
                    sendNativeMessage: (id, msg) => { nativeCalls.push(JSON.stringify(msg)); return Promise.resolve({}); },
                    getManifest: () => ({ permissions: ["proxy", "storage"],
                        browser_specific_settings: { gecko: { id: "probe@selftest.example" } } }) },
                storage: { onChanged: event() },
            };
            """)
        gecko.evaluateScript(ExtensionCompat.compatJS)
        gecko.evaluateScript("""
            chrome.storage.onChanged.fire({ token: { newValue: 1 } }, "local");
            chrome.runtime.onMessage.fire({ __artemisCompatLog: { artemisCompat: "setting.set", name: "proxy" } });
            chrome.runtime.onMessage.fire({ __artemisCompatLog: { artemisCompat: "log", text: "relay-probe" } });
            """)
        let geckoCalls = gecko.evaluateScript("nativeCalls.join(' | ')").toString() ?? ""
        record("compat: a Firefox build's storage write clears no proxy it never set",
            !geckoCalls.contains("setting.clear"), geckoCalls)
        record("compat: the background relays its content world's console reports and nothing else",
            geckoCalls.contains("relay-probe") && !geckoCalls.contains("\"artemisCompat\":\"setting.set\""))

        // userScripts: a script's code becomes package files that native runs in the extension's
        // world; only a MAIN-world one registers through scripting, and messages come over the push port
        let users = JSContext()!
        users.evaluateScript("""
            const event = () => { const fns = new Set(); return { addListener: (f) => fns.add(f),
                removeListener: (f) => fns.delete(f), hasListener: (f) => fns.has(f),
                fire: (...a) => fns.forEach((f) => f(...a)) }; };
            globalThis.files = {};
            globalThis.saved = null;
            globalThis.sent = [];
            globalThis.pushed = event();
            globalThis.URL = function (url) { this.origin = url.split("/").slice(0, 3).join("/"); };
            globalThis.registered = { "artemis-user:Z": { id: "artemis-user:Z" }, own: { id: "own" } };
            globalThis.chrome = { runtime: {
                id: "probe", getManifest: () => ({ permissions: ["userScripts", "scripting"] }),
                getURL: (path) => path, onMessage: event(), onConnect: event(),
                connectNative: () => ({ onMessage: pushed, onDisconnect: event(),
                    postMessage: (m) => sent.push(JSON.stringify(m)) }),
                sendNativeMessage: (id, m) => {
                    if (m.artemisCompat === "userScripts.write") {
                        files[m.name.replace(/-[0-9a-z]+$/, "")] = m.code;
                        return Promise.resolve({ ok: true, path: "__artemis/user/" + m.name + ".js" });
                    }
                    if (m.artemisCompat === "userScripts.registry") {
                        if (m.set) saved = m.set;
                        return Promise.resolve({ ok: true, registry: { world: { messaging: true },
                            scripts: { Old: { id: "Old", js: [{ code: "old();" }], files: [] } } } });
                    }
                    if (m.artemisCompat.startsWith("userScripts.")) sent.push(JSON.stringify(m));
                    return Promise.resolve({ ok: true });
                } },
                tabs: { query: () => Promise.resolve([{ id: 7, url: "https://example.com/" }]) },
                scripting: {
                    registerContentScripts: (list) => { list.forEach((s) => registered[s.id] = s); return Promise.resolve(); },
                    getRegisteredContentScripts: () => Promise.resolve(Object.values(registered)),
                    unregisterContentScripts: ({ ids }) => { ids.forEach((id) => delete registered[id]); return Promise.resolve(); },
                    executeScript: () => Promise.resolve([{ frameId: 0, result: "key" }]),
                } };
            """)
        users.evaluateScript(ExtensionCompat.compatJS)
        users.evaluateScript("""
            globalThis.heard = [];
            chrome.runtime.onMessage.addListener((m) => heard.push("onMessage"));
            chrome.runtime.onUserScriptMessage.addListener((m, sender, reply) => {
                heard.push("user " + m.from + " tab " + sender.tab.id + " frame " + sender.frameId + " " + sender.origin);
                reply(1);
            });
            chrome.userScripts.register([
                { id: "A", matches: ["*://*/*"], includeGlobs: ["*wikipedia.org/wiki/*"], js: [{ code: "globalThis.ranA = true;" }] },
                { id: "M", world: "MAIN", matches: ["*://*/*"], js: [{ code: "1" }] }]);
            """)
        users.evaluateScript("""
            pushed.fire({ event: "userScripts.message", id: "m1", message: JSON.stringify({ from: "A" }),
                frame: { key: "key", url: "https://example.com/a", page: "https://example.com/" } });
            globalThis.runs = ["https://en.wikipedia.org/wiki/Web", "https://example.com/"].map((href) => {
                const scope = { ranA: false };
                new Function("location", "globalThis", files["A-0"])({ href }, scope);
                return scope.ranA;
            });
            """)
        record("compat: only a MAIN-world user script registers through scripting",
            users.evaluateScript("!registered['artemis-user:A'] && registered['artemis-user:M'].world").toString() == "MAIN")
        record("compat: userScripts drop a registration this profile's registry doesn't list",
            users.evaluateScript("!registered['artemis-user:Z'] && !!registered.own").toBool())
        record("compat: userScripts honour include globs, in a file that names no `chrome`",
            users.evaluateScript("runs.join(',') + ' ' + files['A-0'].includes('chrome')").toString() == "true,false false")
        record("compat: an unversioned user-script registry has its files written again",
            users.evaluateScript("files['Old-0'].includes('old();') + ' ' + saved.version + ' ' + saved.order.join(',')")
                .toString() == "true 2 Old,A,M")
        record("compat: a pushed user-script message reaches onUserScriptMessage only, with the sender found by its frame",
            users.evaluateScript("heard.join(',')").toString() == "user A tab 7 frame 0 https://example.com"
                && users.evaluateScript("sent.join(' ')").toString()
                    == #"{"event":"userScripts.listening"} {"artemisCompat":"userScripts.reply","id":"m1","message":"1"}"#,
            users.evaluateScript("heard.join(',') + ' | ' + sent.join(' ')").toString())
        record("compat: the shim and the native probe name a document by the same expression",
            ExtensionCompat.compatJS.contains("const frameKey = () => " + UserScriptWorld.frameKey + ";"))

        // ScriptCat starts its unregister → reset → register pass twice at once; Chrome applies each call whole
        let raced = (0...16).compactMap { lag -> String? in
            let race = JSContext()!
            race.evaluateScript("""
                globalThis.files = { "inject-0": "old" };
                globalThis.registered = { "artemis-user:inject": { id: "artemis-user:inject" } };
                globalThis.failed = [];
                const event = () => ({ addListener() {}, removeListener() {}, hasListener: () => false });
                globalThis.chrome = { runtime: { id: "probe", getManifest: () => ({ permissions: ["userScripts", "scripting"] }),
                    getURL: (path) => path, onMessage: event(), onConnect: event(),
                    sendNativeMessage: (id, m) => {
                        if (m.artemisCompat === "userScripts.write") { files[m.name] = m.code; return Promise.resolve({ ok: true, path: m.name }); }
                        if (m.artemisCompat === "userScripts.delete") m.names.forEach((name) => delete files[name]);
                        if (m.artemisCompat === "userScripts.registry") return Promise.resolve({ ok: true, registry: { version: 2, world: {},
                            scripts: { inject: { id: "inject", world: "MAIN", matches: ["<all_urls>"], js: [{ code: "1" }], files: ["inject-0"] } } } });
                        return Promise.resolve({ ok: true });
                    } },
                    scripting: {
                        registerContentScripts: (list) => list.every((s) => s.js.every((f) => f in files))
                            ? (list.forEach((s) => registered[s.id] = s), Promise.resolve())
                            : Promise.reject(new Error("Unable to find " + list.map((s) => s.js).join())),
                        getRegisteredContentScripts: () => Promise.resolve(Object.values(registered)),
                        unregisterContentScripts: ({ ids }) => { ids.forEach((id) => delete registered[id]); return Promise.resolve(); },
                    } };
                """)
            race.evaluateScript(ExtensionCompat.compatJS)
            race.evaluateScript("""
                const pass = async () => {
                    try {
                        await chrome.userScripts.unregister();
                        await chrome.userScripts.resetWorldConfiguration();
                        await chrome.userScripts.register([{ id: "inject", world: "MAIN", matches: ["<all_urls>"], js: [{ code: "1" }] }]);
                    } catch (e) { if (!/Duplicate/.test(e.message)) failed.push(e.message); }
                };
                pass();
                (async () => { for (let i = 0; i < \(lag); i++) await null; pass(); })();
                """)
            let held = race.evaluateScript(
                "failed.length == 0 && !!registered['artemis-user:inject'] && registered['artemis-user:inject'].js.every((f) => f in files)").toBool()
            return held ? nil : "lag \(lag): " + (race.evaluateScript("failed.join(';')").toString() ?? "")
        }
        record("compat: two user-script passes at once leave the MAIN script registered with its file",
            raced.isEmpty, raced.joined(separator: " | "))

        // declarativeNetRequest: WebKit compiles no regexFilter with alternation or \d \w \s
        let rules = JSContext()!
        rules.evaluateScript("""
            globalThis.held = [];
            globalThis.chrome = { runtime: { sendNativeMessage: () => Promise.resolve({}),
                getManifest: () => ({ permissions: ["declarativeNetRequest"] }) },
                declarativeNetRequest: {
                    getEnabledRulesets: () => Promise.resolve([]),
                    getDynamicRules: () => Promise.resolve(held),
                    updateDynamicRules: (o) => {
                        held = held.filter((r) => !(o.removeRuleIds || []).includes(r.id)).concat(o.addRules || []);
                        return Promise.resolve();
                    } } };
            """)
        rules.evaluateScript(ExtensionCompat.compatJS)
        rules.evaluateScript(##"""
            const redirect = { type: "redirect", redirect: { regexSubstitution: "https://example.com/#url=\\0" } };
            chrome.declarativeNetRequest.updateDynamicRules({ addRules: [
                { id: 5, action: redirect, condition: { resourceTypes: ["main_frame"],
                    regexFilter: "^(?:https?|ftp)://[^\\#\\?]+/[^\\#\\?]+\\.(?:user|tamper)\\.js[^/]*$" } },
                { id: 6, action: redirect, condition: { regexFilter: "^([^?#]+?\\.user(\\.bg|\\.sub)?\\.js)" } },
                { id: 7, action: redirect, condition: { regexFilter: "^a(b|c)+[|]$" } },
                { id: 8, action: redirect, condition: { urlFilter: "a|b" } },
                { id: 9, action: redirect, condition: { regexFilter: "x", requestMethods: ["get"],
                    excludedRequestDomains: ["example.org"] } },
                { id: 10, action: redirect, condition: { regexFilter: "x", requestMethods: ["get"],
                    requestDomains: ["example.org"] } },
                { id: 11, action: redirect, condition: { regexFilter: "^[^\\s/?#]+/\\d+\\W$" } },
                { id: 12, action: redirect, condition: { regexFilter: "^(a(x)|b)c$" } }] });
            globalThis.seen = "";
            """##)
        rules.evaluateScript("""
            globalThis.added = held.map((r) => r.id + " " + (r.condition.regexFilter || r.condition.urlFilter)).join("\\n");
            chrome.declarativeNetRequest.getDynamicRules().then((list) => { seen = list.map((r) => r.id).join(","); });
            chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [5] });
            """)
        record("compat: a regexFilter WebKit cannot compile is spelt out, with one rule per branch of a choice",
            rules.evaluateScript("added").toString() == ##"""
                1500000080 ^https?://[^\#\?]+/[^\#\?]+\.user\.js[^/]*$
                1500000081 ^https?://[^\#\?]+/[^\#\?]+\.tamper\.js[^/]*$
                1500000082 ^ftp://[^\#\?]+/[^\#\?]+\.user\.js[^/]*$
                1500000083 ^ftp://[^\#\?]+/[^\#\?]+\.tamper\.js[^/]*$
                1500000096 ^([^?#]+?\.user(\.bg)?\.js)
                1500000097 ^([^?#]+?\.user(\.sub)?\.js)
                1500000112 ^a(b|c)+[|]$
                1500000128 a|b
                1000000144 x
                1500000160 x
                1500000176 ^[^ \t\n\r\f/?#]+/[0-9]+[^A-Za-z0-9_]$
                1500000192 ^(a(x)|b)c$
                """##,
            rules.evaluateScript("added").toString())
        record("compat: a rule is listed once under its own id, and removing it removes every rule held for it",
            rules.evaluateScript("seen + ' | ' + held.map((r) => r.id).join(',')").toString()
                == "5,6,7,8,9,10,11,12 | 1500000096,1500000097,1500000112,1500000128,1000000144,1500000160,1500000176,1500000192",
            rules.evaluateScript("seen + ' | ' + held.map((r) => r.id).join(',')").toString())
        let methods = """
            held.filter((r) => r.condition.regexFilter === "x").map((r) => r.id + ":" + r.condition.requestMethods
                + "/" + (r.condition.excludedRequestMethods || "none")).join(",")
            """
        record("compat: a rule that excludes request domains is held below every other id, its methods named as excluded too",
            rules.evaluateScript(methods).toString() == "1000000144:get/get,1500000160:get/none", rules.evaluateScript(methods).toString())
        let session = JSContext()!
        session.evaluateScript("""
            globalThis.held = [{ id: 7 }, { id: 2000000001, artemisSessionId: 1 }, { id: 2000000002, artemisSessionId: 5 }];
            globalThis.live = new Set();
            globalThis.chrome = { runtime: {
                    sendNativeMessage: (to, m) => {
                        (m.remove || []).forEach((id) => live.delete(id));
                        (m.add || []).forEach((id) => live.add(id));
                        return Promise.resolve({ live: [...live] });
                    },
                    getManifest: () => ({ permissions: ["declarativeNetRequest"] }) },
                declarativeNetRequest: {
                    getEnabledRulesets: () => Promise.resolve([]),
                    getDynamicRules: () => Promise.resolve(held),
                    updateDynamicRules: (o) => {
                        held = held.filter((r) => !(o.removeRuleIds || []).includes(r.id)).concat(o.addRules || []);
                        return Promise.resolve();
                    },
                    getSessionRules: () => Promise.resolve([]),
                    updateSessionRules: () => Promise.reject(new Error("session store used")) } };
            """)
        session.evaluateScript(ExtensionCompat.compatJS)
        session.evaluateScript("""
            globalThis.seen = [];
            const dnr = chrome.declarativeNetRequest;
            const ids = (list) => list.map((r) => r.id).join(",");
            dnr.getSessionRules().then((list) => seen.push(ids(list)))
              .then(() => dnr.updateSessionRules({ addRules: [{ id: 2 }, { id: 3 }] }))
              .then(() => dnr.getSessionRules()).then((list) => seen.push(ids(list)))
              .then(() => dnr.updateSessionRules({ removeRuleIds: [2] }))
              .then(() => Promise.all([dnr.getSessionRules(), dnr.getDynamicRules()]))
              .then(([s, d]) => seen.push(ids(s), ids(d), JSON.stringify(held)))
              .then(() => Promise.all([dnr.getDynamicRules({ ruleIds: [7] }), dnr.getDynamicRules({ ruleIds: [8000000] }),
                new Promise((done) => dnr.getDynamicRules({ ruleIds: [8000000] }, done))]))
              .then((lists) => { globalThis.filtered = lists.map(ids).join("/") + "/" + lists.length; });
            """)
        let filtered = session.evaluateScript("globalThis.filtered").toString() ?? ""
        record("compat: getDynamicRules answers only the rules under filter.ruleIds, as Chrome does",
            filtered == "7///3", filtered)
        let sessionSeen = session.evaluateScript("seen.join(' | ')").toString() ?? ""
        record("compat: session rules a reloaded extension has not set again read as absent but stay held, in id order",
            sessionSeen == #" | 2,3 | 3 | 7 | [{"id":7},{"id":2000000001,"artemisSessionId":1},"#
                + #"{"id":2000000002,"artemisSessionId":3},{"id":2000000003,"artemisSessionId":5}]"#, sessionSeen)
        let refusing = JSContext()!
        refusing.evaluateScript("""
            globalThis.held = [{ id: 2000000001, artemisSessionId: 9, condition: { urlFilter: "stale" } }];
            globalThis.live = new Set();
            globalThis.writing = 0;
            globalThis.chrome = { runtime: {
                    sendNativeMessage: (to, m) => {
                        if (m.artemisCompat === "rules.writing") writing += m.add;
                        if (m.artemisCompat === "sessionRules.live") {
                            (m.remove || []).forEach((id) => live.delete(id));
                            (m.add || []).forEach((id) => live.add(id));
                        }
                        return Promise.resolve({ live: [...live] });
                    },
                    getManifest: () => ({ permissions: ["declarativeNetRequest"] }) },
                declarativeNetRequest: {
                    getEnabledRulesets: () => Promise.resolve([]),
                    getDynamicRules: () => Promise.resolve(held),
                    updateDynamicRules: (o) => (o.addRules || []).some((r) => r.condition.urlFilter === "bad")
                        ? Promise.reject(new Error("Failed to apply rules."))
                        : (held = held.filter((r) => !(o.removeRuleIds || []).includes(r.id)).concat(o.addRules || []), Promise.resolve()),
                    getSessionRules: () => Promise.resolve([]),
                    updateSessionRules: () => Promise.reject(new Error("session store used")) } };
            """)
        refusing.evaluateScript(ExtensionCompat.compatJS)
        refusing.evaluateScript("""
            const dnr = chrome.declarativeNetRequest;
            const rule = (id, urlFilter) => ({ id, condition: { urlFilter } });
            globalThis.threw = "";
            try { dnr.updateDynamicRules({ addRules: {} }); } catch (e) { threw = e.name; }
            Promise.all([dnr.updateDynamicRules({ addRules: [rule(3, "first"), rule(8, "bad")] }),
                dnr.updateDynamicRules({ addRules: [rule(3, "second")] }),
                dnr.updateSessionRules({ addRules: [rule(9, "bad")] })])
              .then(() => Promise.all([dnr.getDynamicRules(), dnr.getSessionRules()]))
              .then(([d, s]) => { globalThis.after = d.map((r) => r.id + r.condition.urlFilter).join() + "|" + s.length + "|" + writing + threw; });
            """)
        let retried = refusing.evaluateScript("globalThis.after").toString() ?? ""
        record("compat: a refused merged rule write is retried call by call in order, and a refused call changes neither rules nor live session ids",
            retried == "3second|0|0TypeError", retried)
        record("compat: shim defines chrome.proxy.settings",
            js.evaluateScript("typeof chrome.proxy.settings.set").toString() == "function"
                && js.evaluateScript("typeof chrome.proxy.onProxyError.addListener").toString()
                    == "function")
        record("compat: shim defines privacy.network settings",
            js.evaluateScript(
                "typeof chrome.privacy.network.webRTCIPHandlingPolicy.get").toString()
                == "function")
        record("compat: shim fills in i18n.detectLanguage",
            js.evaluateScript("typeof chrome.i18n.detectLanguage").toString() == "function")
        record("compat: shim fills in action.setBadgeTextColor",
            js.evaluateScript("typeof chrome.action.setBadgeTextColor").toString() == "function")
        record("compat: shim rebinds methods so detached calls work",
            js.evaluateScript("""
                (() => { const q = chrome.webRequest.onAuthRequired.addListener;
                         try { q(() => {}); return "ok"; } catch (e) { return e.message; } })()
                """).toString() == "ok")
        js.evaluateScript("""
            chrome.webRequest.onAuthRequired.addListener(
                (details, cb) => { cb({ authCredentials: { username: "user", password: "pw" } }); },
                { urls: ["<all_urls>"] }, ["responseHeaders", "asyncBlocking"]);
            chrome.proxy.settings.set({ value: { mode: "fixed_servers",
                rules: { singleProxy: { scheme: "https", host: "h.test", port: 443 } } } }, () => {});
            """)
        // JSC drains microtasks when the call stack empties, so both the
        // settings.set bridge call and the credential preflight have landed
        let calls = js.evaluateScript("JSON.stringify(nativeCalls)").toString() ?? ""
        record("compat: shim bridges settings.set over sendNativeMessage",
            calls.contains("\"artemisCompat\":\"setting.set\"") && calls.contains("h.test"))
        record("compat: shim solicits proxy credentials from the auth handler",
            calls.contains("\"artemisCompat\":\"proxy.credentials\"")
                && calls.contains("\"username\":\"user\""))

        // --- the password-manager surfaces ------------------------------
        record("compat: shim fills chrome.idle",
            js.evaluateScript("typeof chrome.idle.queryState").toString() == "function"
                && js.evaluateScript("typeof chrome.idle.setDetectionInterval").toString()
                    == "function"
                && js.evaluateScript("typeof chrome.idle.onStateChanged.addListener").toString()
                    == "function")
        js.evaluateScript("""
            chrome.idle.onStateChanged.addListener(() => {});
            chrome.idle.queryState(60).then((s) => { globalThis.idleState = s; });
            chrome.notifications.create({ title: "probe", message: "hello" },
                (id) => { globalThis.noteId = id; });
            """)
        record("compat: idle.queryState answers active with no native data",
            js.evaluateScript("globalThis.idleState").toString() == "active")
        record("compat: notifications.create delivers an id to its callback",
            js.evaluateScript("typeof globalThis.noteId").toString() == "string")
        let pwCalls = js.evaluateScript("JSON.stringify(nativeCalls)").toString() ?? ""
        record("compat: notifications bridge to native diagnostics",
            pwCalls.contains("\"artemisCompat\":\"notifications.show\""))
        record("compat: privacy.services password settings exist",
            js.evaluateScript(
                "typeof chrome.privacy.services.passwordSavingEnabled.get").toString()
                == "function")

        // the real system idle clock behind the shim: read it twice and watch it move, allowing
        // for a reset if someone touches the machine. an unattended run can be an hour idle
        let firstIdle = await bridge.handle(["artemisCompat": "idle.query"], from: "selftest", in: Profile.defaultID)
        try? await Task.sleep(for: .milliseconds(1100))
        let secondIdle = await bridge.handle(["artemisCompat": "idle.query"], from: "selftest", in: Profile.defaultID)
        let before = firstIdle["seconds"] as? Int
        let after = secondIdle["seconds"] as? Int
        record("compat: idle.query reports live system idle seconds",
            (before.map { $0 >= 0 } ?? false) && (after.map { $0 >= 0 } ?? false)
                && (after! >= before! || after! < 2)
                && secondIdle["locked"] as? Bool == false,
            "\(before.map(String.init) ?? "nil") → \(after.map(String.init) ?? "nil")s")

        // the Safari-flavoured endpoint Bitwarden routes through: clipboard round-trip (preserving
        // whatever the user had), biometrics honestly declined, and no host at all for an
        // extension without both clipboard permissions
        let pasteboard = NSPasteboard.general
        let userClipboard = pasteboard.string(forType: .string)
        if let bitwarden = await throwawayContext(["permissions": ["clipboardRead", "clipboardWrite"]]),
            let stranger = await throwawayContext(["permissions": ["clipboardWrite"]])
        {
            bitwarden.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            stranger.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            _ = await PasswordManagerBridge.handle(
                ["command": "copyToClipboard", "data": "artemis-pw-probe"], from: bitwarden)
            let readBack = await PasswordManagerBridge.handle(["command": "readFromClipboard"], from: bitwarden) as? String
            record("compat: bitwarden clipboard bridge round-trips",
                readBack == "artemis-pw-probe", "read=\(readBack ?? "nil")")
            record("compat: the bitwarden endpoint is missing to an extension that can't read the clipboard",
                await PasswordManagerBridge.handle(["command": "readFromClipboard"], from: stranger) == nil)
            let note = ExtensionAPIBridge.notification(
                ["title": "Artemis", "body": "Update ready", "context": "System"], from: bitwarden)
            record(
                "compat: an extension's notification names the extension, whatever it says of itself",
                note.subtitle == "Artemis Throwaway Probe" && note.title == "Artemis" && note.body == "System\nUpdate ready",
                "\(note.subtitle) | \(note.body)")
            let export = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString).command")
            let panel = PasswordManagerBridge.destination
            PasswordManagerBridge.destination = { _ in export }
            _ = await PasswordManagerBridge.handle(
                ["command": "downloadFile", "data": #"{"fileName":"export.command","blobData":"echo","blobOptions":{"type":"text/plain"}}"#],
                from: bitwarden)
            PasswordManagerBridge.destination = panel
            let written = try? String(contentsOf: export, encoding: .utf8)
            record(
                "compat: a file saved through the bitwarden endpoint is quarantined like any download",
                written == "echo" && getxattr(export.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0, written ?? "nil")
            try? FileManager.default.removeItem(at: export)
            let bio = await PasswordManagerBridge.handle(
                ["command": "getBiometricsStatus", "messageId": 7], from: bitwarden) as? [String: Any]
            let bioInner = bio?["message"] as? [String: Any]
            record("compat: bitwarden biometrics reported unsupported (honest)",
                bioInner?["response"] as? Int == 5 && bioInner?["messageId"] as? Int == 7)
        } else {
            record("compat: bitwarden probe contexts build", false)
        }
        pasteboard.clearContents()
        if let userClipboard { pasteboard.setString(userClipboard, forType: .string) }
        // after the clipboard is the user's again: the answer takes ten seconds
        if let bitwarden = await throwawayContext(["permissions": ["clipboardRead", "clipboardWrite"]]) {
            bitwarden.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            let asked = ContinuousClock.now
            let reply = await PasswordManagerBridge.handle(["command": "sleep"], from: bitwarden)
            let waited = ContinuousClock.now - asked
            record("compat: bitwarden's sleep is answered after ten seconds, as its own host answers it",
                reply != nil && waited >= .seconds(9.5), "\(waited) reply \(reply != nil)")
        }

        let spelled = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-spelled-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: spelled) }
        try? FileManager.default.createDirectory(at: spelled, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "SelfTest Spelling", "version": "1.0", "action": [String: Any](),
            "commands": ["_execute_action": ["suggested_key": ["default": "Ctrl + Shift + Y", "mac": "Command + Shift + Y"]],
                "play": ["suggested_key": ["default": "Alt + P"], "description": "p"]],
            "web_accessible_resources": [["resources": ["a.svg"], "matches": ["https://*/*", "ftp://*/*"]]],
            "externally_connectable": ["matches": ["https://*.example.com:*/*"]],
        ] as [String: Any]).write(to: spelled.appendingPathComponent("manifest.json"))
        ExtensionCompat.patchIfNeeded(packageRoot: spelled)
        if let parsed = try? await WKWebExtension(resourceBaseURL: spelled) {
            let errors = parsed.errors.map { ($0 as NSError).localizedDescription }
                .filter { ["suggested_key", "web_accessible_resources", "externally_connectable"].contains(where: $0.contains) }
            let keys = WKWebExtensionContext(for: parsed).commands
                .map { "\($0.id)=\($0.activationKey ?? "nil")/\($0.modifierFlags.rawValue)" }.sorted()
            record("compat: Chrome's spaced shortcuts, ftp sites and port wildcards load as Chrome reads them",
                errors.isEmpty && keys == ["_execute_action=y/1179648", "play=p/524288"], (errors + keys).joined(separator: "; "))
        } else { record("compat: Chrome's spaced shortcuts, ftp sites and port wildcards load as Chrome reads them", false) }

        await testAPIBridgeShim()
        await testSecurityHardening()
    }

    /// an unloaded context over a throwaway manifest: it holds nothing it isn't granted here
    private static func throwawayContext(_ manifest: [String: Any]) async -> WKWebExtensionContext? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-context-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let full = manifest.merging(
            ["manifest_version": 3, "name": "Artemis Throwaway Probe", "version": "1.0"]) { mine, _ in mine }
        try? JSONSerialization.data(withJSONObject: full).write(to: root.appendingPathComponent("manifest.json"))
        guard let parsed = try? await WKWebExtension(resourceBaseURL: root) else { return nil }
        return WKWebExtensionContext(for: parsed)
    }

    /// what an extension reaches past its grants: pages through a user script's text, other schemes and
    /// origins through a fetch's redirects, a token through a frame or cleartext sign-in, a disk through a zip
    private static func testSecurityHardening() async {
        let leak = "} globalThis.leaked = 1; {"
        let gateWorld = WKContentWorld.world(name: "Artemis.SelfTest.UserScriptGate")
        let granted = ["http://localhost/*"]
        let scripts = [
            UserScriptWorld.script(leak, ["matches": ["<all_urls>"]], granted: granted, in: .page),
            UserScriptWorld.script(leak, ["matches": ["*://*/*"], "runAt": "document_start"], granted: granted, in: gateWorld),
            UserScriptWorld.script("globalThis.ran = 1;", ["matches": ["<all_urls>"]], granted: granted, in: .page),
            UserScriptWorld.script("globalThis.everywhere = 1;", [:], granted: ["<all_urls>"], in: .page),
        ].compactMap { $0 }
        let ungrantedNil = UserScriptWorld.script("globalThis.leaked = 1;", ["matches": ["<all_urls>"]], granted: [], in: .page)
        let configuration = WKWebViewConfiguration()
        scripts.forEach(configuration.userContentController.addUserScript)
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        func ran(at base: String) async -> String {
            page.loadHTMLString("<p>probe</p>", baseURL: URL(string: base))
            await settle(.seconds(5)) {
                guard !page.isLoading, page.url?.absoluteString == base else { return false }
                return (try? await page.evaluateJavaScript("document.readyState") as? String) == "complete"
            }
            let main = (try? await page.evaluateJavaScript("[typeof leaked, typeof ran, typeof everywhere].join()") as? String) ?? "err"
            let own = (try? await page.evaluateJavaScript("typeof leaked", in: nil, contentWorld: gateWorld) as? String) ?? "err"
            return main + "," + own
        }
        let ungranted = await ran(at: "http://127.0.0.1:9/")
        let grantedHost = await ran(at: "http://localhost:9/")
        record("user scripts: a script's text can't run it past the extension's host access, which WebKit enforces",
            scripts.count == 4 && ungrantedNil == nil && ungranted == "undefined,undefined,number,undefined"
                && grantedHost.hasPrefix("number,number,number"),
            "ungranted \(ungranted), granted \(grantedHost)")

        let start = URL(string: "https://granted.example/feed")!
        func hop(_ target: String, _ redirects: BridgedFetchRedirects) async -> (auth: String?, proxy: String?, ended: Bool) {
            let task = URLSession.shared.dataTask(with: start)
            defer { task.cancel() }
            var next = URLRequest(url: URL(string: target)!)
            next.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
            next.setValue("Basic proxy", forHTTPHeaderField: "Proxy-Authorization")
            let moved = HTTPURLResponse(url: start, statusCode: 302, httpVersion: nil, headerFields: nil)!
            let request = await withCheckedContinuation { done in
                redirects.urlSession(.shared, task: task, willPerformHTTPRedirection: moved, newRequest: next) { done.resume(returning: $0) }
            }
            return (request?.value(forHTTPHeaderField: "Authorization"), request?.value(forHTTPHeaderField: "Proxy-Authorization"),
                request == nil && task.state != .suspended)
        }
        var guarded: [String] = []
        for redirects in [BridgedFetchRedirects(), BridgedFetchRedirects { _ in true }] {
            let same = await hop("https://granted.example/next", redirects)
            let moved = [
                await hop("https://elsewhere.example/", redirects), await hop("https://granted.example:8443/", redirects),
                await hop("http://granted.example/next", redirects),
            ]
            let refused = [await hop("file:///etc/hosts", redirects), await hop("artemis-probe:feed", redirects)]
            guarded.append([
                same.auth == "Bearer secret" && same.proxy == "Basic proxy",
                moved.allSatisfy { $0.auth == nil && $0.proxy == nil && !$0.ended },
                refused.allSatisfy(\.ended),
            ].map(String.init).joined(separator: "/"))
        }
        record("bridge gate: a redirect keeps credentials to its origin and never leaves http(s)",
            guarded == ["true/true/true", "true/true/true"], "\(guarded)")

        if let identity = await throwawayContext(["permissions": ["identity"]]) {
            var replies: [String] = []
            // a page that loads and fails answers "User interaction required."
            for url in ["http://idp.example/auth", "file:///etc/hosts", "http://127.0.0.1:9/auth"] {
                let reply = await ExtensionAPIBridge.shared.handle(
                    ["artemisCompat": "identity.launch", "url": url, "interactive": false], for: identity)
                replies.append(reply?["error"] as? String == "Authorization page could not be loaded." ? "refused" : "loaded")
            }
            record("identity: a sign-in page must be https, or http on this Mac",
                replies == ["refused", "refused", "loaded"], "\(replies)")
        } else {
            record("identity: a throwaway context builds", false)
        }
        let redirectHost = "redirect.selftest.example"
        var flows: [String] = []
        for (status, body) in [
            ("302 Found\r\nLocation: https://\(redirectHost)/cb?code=1", ""),
            ("302 Found\r\nLocation: http://\(redirectHost)/cb?code=1", ""),
            ("200 OK", #"<iframe src="https://\#(redirectHost)/cb?code=frame"></iframe>"#),
        ] {
            guard let server = serveLoopback(body, status: status) else {
                flows.append("no server")
                continue
            }
            let flow = AuthFlow(url: URL(string: "http://127.0.0.1:\(server.port)/auth")!, redirectHost: redirectHost,
                title: "probe", dataStore: .nonPersistent())
            flows.append(await flow.run(interactive: false)?.absoluteString ?? "nil")
            shutdown(server.socket, SHUT_RDWR)
            close(server.socket)
        }
        record("identity: a sign-in ends with its redirect only from the main frame, over https",
            flows == ["https://\(redirectHost)/cb?code=1", "nil", "nil"], "\(flows)")

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("selftest-zipcap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let big = folder.appendingPathComponent("big/payload", isDirectory: true)
        let many = folder.appendingPathComponent("many/payload", isDirectory: true)
        try? fm.createDirectory(at: big, withIntermediateDirectories: true)
        try? fm.createDirectory(at: many, withIntermediateDirectories: true)
        // sparse: 256 MB of zeros that deflate to a few hundred KB
        fm.createFile(atPath: big.appendingPathComponent("zeros.bin").path, contents: nil)
        if let zeros = try? FileHandle(forWritingTo: big.appendingPathComponent("zeros.bin")) {
            try? zeros.truncate(atOffset: 256 << 20)
            try? zeros.close()
        }
        for i in 0..<40 { fm.createFile(atPath: many.appendingPathComponent("\(i).txt").path, contents: Data("\(i)".utf8)) }
        func zip(_ source: URL) async -> URL {
            let archive = source.deletingLastPathComponent().appendingPathComponent("archive.zip")
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", source.path, archive.path]
            try? ditto.run()
            while ditto.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
            try? fm.removeItem(at: source)
            return archive
        }
        let bigZip = await zip(big), manyZip = await zip(many)
        let out = { (name: String) in folder.appendingPathComponent(name, isDirectory: true) }
        let tooBig = await ZipArchive.extract(bigZip, to: out("big-out"), maxBytes: 8 << 20)
        let tooMany = await ZipArchive.extract(manyZip, to: out("many-out"), maxEntries: 20)
        let fits = await ZipArchive.extract(manyZip, to: out("fits-out"))
        let left = [out("big-out"), out("many-out")].filter { fm.fileExists(atPath: $0.path) }.count
        record("zip: unpacking stops at a cap on the bytes and entries it has written, and leaves nothing behind",
            !tooBig && !tooMany && fits && left == 0 && fm.fileExists(atPath: out("fits-out").appendingPathComponent("39.txt").path),
            "big \(tooBig), many \(tooMany), fits \(fits), left \(left)")
    }

    /// the shim's API fills, in a bare JS engine with a manifest-bearing stub, plus the
    /// install-time pieces they rest on: the Web Store id and the redirect host
    private static func testAPIBridgeShim() async {
        let js = JSContext()!
        js.exceptionHandler = { _, e in note("bridge shim JS exception: \(e?.toString() ?? "?")") }
        js.evaluateScript("""
            globalThis.nativeCalls = [];
            globalThis.browser = globalThis.chrome = {
                runtime: {
                    id: "probe-id",
                    getURL: (p) => "webkit-extension://probe-id/" + p,
                    getManifest: () => ({ name: "Probe", version: "1",
                        permissions: ["tabGroups", "storage", "offscreen", "identity", "sidePanel",
                            "downloads", "search"],
                        artemis_redirect_host: "abcdefghijklmnopabcdefghijklmnop.chromiumapp.org" }),
                    sendNativeMessage: (id, msg) => {
                        nativeCalls.push(msg);
                        const replies = {
                            "contexts.list": { offscreen: "webkit-extension://probe-id/off.html" },
                            "offscreen.create": { ok: true },
                            "identity.launch": { url: "https://x.chromiumapp.org/cb?code=1" },
                        };
                        return Promise.resolve(replies[msg.artemisCompat] || { ok: true });
                    },
                },
                tabs: { query: (q, cb) => cb ? cb([{ id: 1 }]) : Promise.resolve([{ id: 1 }]) },
                storage: {},
                action: {},
            };
            """)
        js.evaluateScript(ExtensionCompat.compatJS)
        let typeOf = { (path: String) in js.evaluateScript("typeof \(path)").toString() ?? "" }
        record("bridge shim: offscreen, identity, sidePanel, management, downloads, search exist",
            ["chrome.offscreen.createDocument", "chrome.identity.launchWebAuthFlow",
             "chrome.sidePanel.open", "chrome.management.getSelf", "chrome.downloads.download",
             "chrome.search.query", "chrome.runtime.getContexts", "chrome.tabGroups.query",
             "chrome.action.getUserSettings", "chrome.storage.managed.get"]
                .allSatisfy { typeOf($0) == "function" })
        record("bridge shim: getRedirectURL answers with the store-registered host",
            js.evaluateScript("chrome.identity.getRedirectURL('cb')").toString()
                == "https://abcdefghijklmnopabcdefghijklmnop.chromiumapp.org/cb")
        js.evaluateScript("""
            chrome.offscreen.createDocument({ url: "off.html", reasons: ["DOM_PARSER"],
                justification: "probe" }).then(() => { globalThis.created = true; });
            chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })
                .then((c) => { globalThis.contexts = c.length + ":" + c[0].documentUrl; });
            chrome.identity.launchWebAuthFlow({ url: "https://idp.test/auth", interactive: true })
                .then((u) => { globalThis.redirect = u; });
            chrome.storage.managed.get(null).then((v) => { globalThis.managed = JSON.stringify(v); });
            chrome.tabs.query({}).then((t) => { globalThis.groupId = t[0].groupId; });
            chrome.tabs.query({}, (t) => { globalThis.groupIdCallback = t[0].groupId; });
            chrome.management.getSelf().then((m) => { globalThis.selfName = m.name; });
            """)
        let calls = js.evaluateScript("JSON.stringify(nativeCalls)").toString() ?? ""
        record("bridge shim: createDocument sends the resolved extension URL",
            calls.contains("\"url\":\"webkit-extension://probe-id/off.html\"")
                && js.evaluateScript("globalThis.created").toBool())
        record("bridge shim: getContexts lists the offscreen document",
            js.evaluateScript("globalThis.contexts").toString()
                == "1:webkit-extension://probe-id/off.html")
        record("bridge shim: launchWebAuthFlow resolves with the captured redirect",
            js.evaluateScript("globalThis.redirect").toString()
                == "https://x.chromiumapp.org/cb?code=1")
        record("bridge shim: storage.managed is an empty area",
            js.evaluateScript("globalThis.managed").toString() == "{}")
        record("bridge shim: tabs carry TAB_GROUP_ID_NONE in both call forms",
            js.evaluateScript("globalThis.groupId").toInt32() == -1
                && js.evaluateScript("globalThis.groupIdCallback").toInt32() == -1)
        record("bridge shim: management.getSelf describes this extension",
            js.evaluateScript("globalThis.selfName").toString() == "Probe")

        // a CRX3 package: magic, version 3, header length, CrxFileHeader { 3: proof { 1: key,
        // 2: signature }, 10000: SignedData { 1: crx_id } }, then the zip
        let zip = Data([0x50, 0x4B, 0x03, 0x04]) + Data("selftest".utf8)
        func varint(_ value: Int) -> [UInt8] {
            value < 0x80 ? [UInt8(value)] : [UInt8(value & 0x7F | 0x80), UInt8(value >> 7)]
        }
        func crx(claiming id: [UInt8], signedBy key: P256.Signing.PrivateKey) -> Data {
            let signed: [UInt8] = [0x0A, 16] + id
            let message = Data("CRX3 SignedData\0".utf8) + Data([UInt8(signed.count), 0, 0, 0] + signed) + zip
            let spki = [UInt8](key.publicKey.derRepresentation)
            let signature = [UInt8]((try? key.signature(for: message))?.derRepresentation ?? Data())
            let proof = [0x0A] + varint(spki.count) + spki + [0x12] + varint(signature.count) + signature
            let header = [0x1A] + varint(proof.count) + proof + [0x82, 0xF1, 0x04, UInt8(signed.count)] + signed
            return Data(Array("Cr24".utf8) + [3, 0, 0, 0, UInt8(header.count & 0xFF), UInt8(header.count >> 8), 0, 0] + header)
                + zip
        }
        func store(_ package: Data, as kind: String, fromStore: Bool = false) async -> String? {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString).\(kind)")
            defer { try? FileManager.default.removeItem(at: file) }
            try? package.write(to: file)
            return try? await ExtensionInstaller.install(from: file, fromStore: fromStore)
        }
        func kept(_ file: String, of id: String) -> Data? {
            try? Data(contentsOf: ExtensionInstaller.storageRoot.appendingPathComponent(id).appendingPathComponent(file))
        }
        let signer = P256.Signing.PrivateKey()
        let proved = Array(SHA256.hash(data: signer.publicKey.derRepresentation).prefix(16))
        let provedID = String(proved.flatMap { [$0 >> 4, $0 & 15] }.map { Character(UnicodeScalar(97 + $0)) })
        let honest = crx(claiming: proved, signedBy: signer)
        let honestID = await store(honest, as: "crx")
        record("bridge: a CRX is stored under the id its signing key proves",
            honestID == provedID && kept(ExtensionInstaller.packageOriginFile, of: provedID) == Data(provedID.utf8)
                && kept("extension.zip", of: provedID) == zip,
            "\(honestID ?? "refused"), want \(provedID)")
        ExtensionInstaller.removeStorage(forID: provedID)
        let claimed = await store(crx(claiming: (0..<16).map { UInt8($0 * 17) }, signedBy: signer), as: "crx")
        record("bridge: a CRX claiming an id its key does not prove is refused", claimed == nil, claimed ?? "")
        let changed = await store(honest.dropLast() + [0], as: "crx")
        record("bridge: a CRX changed after signing is refused", changed == nil, changed ?? "")
        // field 10000 with a ten-byte varint length that decodes negative
        let negative: [UInt8] = [0x82, 0xF1, 0x04] + [UInt8](repeating: 0xFF, count: 9) + [0x01, 0, 0]
        let unsigned = [
            await store(zip, as: "crx"),
            await store(Data(Array("Cr24".utf8) + [3, 0, 0, 0, UInt8(negative.count), 0, 0, 0] + negative) + zip, as: "crx"),
        ]
        record("bridge: a bare zip or a broken header is refused as a CRX", unsigned == [nil, nil], "\(unsigned)")
        ([claimed, changed] + unsigned).compactMap { $0 }.forEach(ExtensionInstaller.removeStorage(forID:))
        let crxFile = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString).crx")
        defer { try? FileManager.default.removeItem(at: crxFile) }
        try? honest.write(to: crxFile)
        async let first = ExtensionInstaller.install(from: crxFile)
        async let second = ExtensionInstaller.install(from: crxFile)
        let storedIDs = [try? await first, try? await second].compactMap { $0 }
        storedIDs.forEach(ExtensionInstaller.removeStorage(forID:))
        record("bridge: two installs of one CRX at once are stored apart",
            Set(storedIDs).count == 2, storedIDs.joined(separator: ", "))

        // an xpi's add-on id is only its manifest's word, so it counts when Artemis fetched the package
        let addon = ["browser_specific_settings": ["gecko": ["id": "selftest@artemis"]]]
        var identities: [String] = []
        for fromStore in [false, true] {
            guard let id = await store(zip, as: "xpi", fromStore: fromStore),
                let context = await throwawayContext(["permissions": ["clipboardRead", "clipboardWrite"]])
            else { continue }
            context.uniqueIdentifier = id
            context.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            let host = ExtensionCompat.redirectHost(storedID: id, manifest: addon)
            let answered = await PasswordManagerBridge.handle(["command": "getBiometricsStatus"], from: context) != nil
            identities.append((host.hasSuffix(".extensions.allizom.org") ? "add-on" : host == id + ".chromiumapp.org" ? "none" : host)
                + (answered ? " host" : " no host"))
            ExtensionInstaller.removeStorage(forID: id)
        }
        record("bridge: an xpi picked from disk keeps no add-on identity and no native host; a store download keeps both",
            identities == ["none no host", "add-on host"], "\(identities)")

        let storedID = "selftest-redirect-\(UUID().uuidString)"
        let stored = ExtensionInstaller.storageRoot.appendingPathComponent(storedID, isDirectory: true)
        defer { ExtensionInstaller.removeStorage(forID: storedID) }
        let storedPackage = stored.appendingPathComponent("unpacked", isDirectory: true)
        try? FileManager.default.createDirectory(at: storedPackage, withIntermediateDirectories: true)
        try? "knheggckgoiihginacbkhaalnibhilkk".write(
            to: stored.appendingPathComponent(ExtensionInstaller.packageOriginFile),
            atomically: true, encoding: .utf8)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Redirect", "version": "1",
            "background": ["service_worker": "bg.js"],
        ]).write(to: storedPackage.appendingPathComponent("manifest.json"))
        try? "".write(to: storedPackage.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        _ = await ExtensionCompat.prepare(storedID: storedID)
        let patched = (try? Data(contentsOf: storedPackage.appendingPathComponent("manifest.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        record("bridge: the patch bakes the Web Store redirect host into the manifest",
            patched[ExtensionCompat.redirectHostKey] as? String
                == "knheggckgoiihginacbkhaalnibhilkk.chromiumapp.org",
            patched[ExtensionCompat.redirectHostKey] as? String ?? "nil")
        if let planted = await throwawayContext(
            ["permissions": ["identity"], ExtensionCompat.redirectHostKey: "victim.invalid"])
        {
            let launch = { (url: String) async -> String? in
                await ExtensionAPIBridge.shared.handle(
                    ["artemisCompat": "identity.launch", "url": url, "interactive": false], for: planted
                )?["url"] as? String
            }
            let toPlanted = await launch("https://victim.invalid/cb?code=1")
            let toOwn = await launch("https://\(planted.uniqueIdentifier.lowercased()).chromiumapp.org/cb?code=1")
            record("bridge: identity.launch stops at its own redirect host, never the manifest's",
                toPlanted == nil && toOwn.flatMap(URL.init(string:))?.host()
                    == planted.uniqueIdentifier.lowercased() + ".chromiumapp.org",
                "planted \(toPlanted ?? "nil"), own \(toOwn ?? "nil")")
        } else {
            record("bridge: identity.launch stops at its own redirect host, never the manifest's", false, "no context")
        }

        // a package that ships the patch's own keys, or the origin sidecar, gets neither trusted
        let premarked = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-premarked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: premarked) }
        try? FileManager.default.createDirectory(at: premarked, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Premarked", "version": "1",
            "background": ["service_worker": "bg.js"],
            ExtensionCompat.markerKey: ExtensionCompat.shimVersion, ExtensionCompat.redirectHostKey: "victim.example",
        ]).write(to: premarked.appendingPathComponent("manifest.json"))
        try? "".write(to: premarked.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "knheggckgoiihginacbkhaalnibhilkk".write(
            to: premarked.appendingPathComponent(ExtensionInstaller.packageOriginFile.uppercased()),
            atomically: true, encoding: .utf8)
        if let premarkedID = try? await ExtensionInstaller.install(from: premarked) {
            defer { ExtensionInstaller.removeStorage(forID: premarkedID) }
            let premarkedRoot = ExtensionInstaller.storageRoot.appendingPathComponent(premarkedID, isDirectory: true)
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: premarkedRoot.path)) ?? []
            let plantedAtInstall = entries.contains {
                $0.caseInsensitiveCompare(ExtensionInstaller.packageOriginFile) == .orderedSame
            }
            // a folder stored before the installer dropped the sidecar
            try? "knheggckgoiihginacbkhaalnibhilkk".write(
                to: premarkedRoot.appendingPathComponent(ExtensionInstaller.packageOriginFile),
                atomically: true, encoding: .utf8)
            _ = await ExtensionCompat.prepare(storedID: premarkedID)
            let repatched = (try? Data(contentsOf: premarkedRoot.appendingPathComponent("manifest.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let host = repatched[ExtensionCompat.redirectHostKey] as? String
            record("bridge: a package's own artemis_ keys and origin sidecar are dropped at install",
                !plantedAtInstall && host == premarkedID.lowercased() + ".chromiumapp.org"
                    && ((repatched["background"] as? [String: Any])?["scripts"] as? [String])?.first
                        == "__artemis/compat.js"
                    && !FileManager.default.fileExists(
                        atPath: premarkedRoot.appendingPathComponent(ExtensionInstaller.packageOriginFile).path),
                host ?? "nil")
        } else {
            record("bridge: a package's own artemis_ keys and origin sidecar are dropped at install", false, "install failed")
        }
        let packedID = "selftest-packed-" + UUID().uuidString.lowercased()
        let packed = ExtensionInstaller.storageRoot.appendingPathComponent(packedID, isDirectory: true)
        try? FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        try? Data("not an archive".utf8).write(to: packed.appendingPathComponent("extension.zip"))
        let handed = await ExtensionCompat.prepare(storedID: packedID)
        record(
            "bridge: an archive that won't unpack is refused, never loaded with its keys unread",
            handed == nil, handed?.lastPathComponent ?? "nil")
        ExtensionInstaller.removeStorage(forID: packedID)

        // user-script files and registries are each profile's own
        let scriptsID = "selftest-userscripts-\(UUID().uuidString)"
        let scriptsRoot = ExtensionInstaller.storageRoot.appendingPathComponent(scriptsID, isDirectory: true)
        defer { ExtensionInstaller.removeStorage(forID: scriptsID) }
        try? FileManager.default.createDirectory(at: scriptsRoot, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Scripts", "version": "1"])
            .write(to: scriptsRoot.appendingPathComponent("manifest.json"))
        if let scripts = await throwawayContext(["permissions": ["userScripts"]]) {
            scripts.uniqueIdentifier = scriptsID
            let other = UUID(uuidString: "5E1F7E57-0000-4000-8000-00000000BEEF")!
            let files = { (type: String, message: [String: Any], profile: UUID) in
                ExtensionData.userScriptFiles(type, message, for: scripts, in: profile)
            }
            let paths = [Profile.defaultID, other].map {
                files("userScripts.write", ["name": "1-0", "code": "x"], $0)["path"] as? String ?? "nil"
            }
            _ = files("userScripts.registry", ["set": ["scripts": ["1": ["id": "1"]]]], other)
            let defaultRegistry = files("userScripts.registry", [:], Profile.defaultID)["registry"] as? [String: Any]
            record("bridge: user scripts and their registry are each profile's own",
                paths == ["__artemis/user/1-0.js", "__artemis/user/\(other.uuidString)/1-0.js"]
                    && FileManager.default.fileExists(atPath: scriptsRoot.appendingPathComponent(paths[1]).path)
                    && defaultRegistry?.isEmpty == true,
                paths.joined(separator: ", "))
        }
        let refusedSince = await ExtensionData.removeWebsiteData(
            ["cookies"], ["since": 1_000.0, "origins": ["https://selftest.example"]], from: .nonPersistent())
        let wholeSite = await ExtensionData.removeWebsiteData(
            ["cookies"], ["origins": ["https://selftest.example"]], from: .nonPersistent())
        record("bridge: browsingData.remove refuses a since it can't honour for a site",
            !refusedSince && wholeSite)
        if let sessions = await throwawayContext(["permissions": ["sessions"]]) {
            let recent = await ExtensionAPIBridge.shared.handleBrowserData(
                "sessions.recent", ["maxResults": -1], for: sessions)
            record("bridge: a negative maxResults answers empty rather than trapping",
                ExtensionData.history([], matching: ["maxResults": -1]).isEmpty
                    && (recent?["sessions"] as? [Any])?.isEmpty == true)
        }

        record("bridge: page notifications are not mistaken for an extension's",
            !ExtensionAPIBridge.shared.notificationResponded(
                "\(UUID().uuidString)/1", clicked: true)
                && ExtensionAPIBridge.shared.notificationResponded(
                    "extension/unknown-context/1", clicked: true))
        let marked: [String: Any] = [
            ExtensionCompat.markerKey: true,
            "permissions": ["proxy", "browsingData", "webRequestAuthProvider", "webRequestBlocking", "privacy"],
        ]
        let vpn = ExtensionManager.permissionCoverage(of: marked)
        let authOnly = ExtensionManager.permissionCoverage(
            of: [ExtensionCompat.markerKey: true, "permissions": ["webRequestAuthProvider"]])
        record(
            "bridge: what the shim fills isn't listed as missing, and a proxy's login counts as filled",
            vpn.missing == ["webRequestBlocking"] && vpn.bridged.contains("browsingData")
                && vpn.bridged.contains("webRequestAuthProvider") && authOnly.missing == ["webRequestAuthProvider"],
            "bridged \(vpn.bridged), missing \(vpn.missing), auth only \(authOnly.missing)")
        record("bridge: unsupportedAPIs no longer claims devtools, which WebKit has",
            !ExtensionManager.unsupportedAPIs.contains("devtools")
                && ExtensionCompat.shimmedPermissions.isSubset(of: ExtensionManager.unsupportedAPIs))
    }
}
#endif
