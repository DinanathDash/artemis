// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// session rules written from an extension page and its background at once, a writer that took its turn
    /// and went away, one that keeps it, and a context gone before it asks
    static func testRuleWriters() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("dnrwriters: a main window", false) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-dnrwriters-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Rule Writers", "version": "1.0",
            "background": ["service_worker": "bg.js"], "permissions": ["declarativeNetRequest"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        let rule = #"""
            const dnr = chrome.declarativeNetRequest;
            const rule = (id) => ({ id, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||writers" + id + ".selftest.example^" } });
            """#
        try? (rule + #"""
            chrome.runtime.onMessage.addListener((message, sender, reply) => {
              (async () => {
                for (const id of message.ids) {
                  await dnr.updateSessionRules(message.add ? { addRules: [rule(id)] } : { removeRuleIds: [id] });
                }
                reply("done");
              })();
              return true;
            });
            chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "dnrwriters" });
            """#).write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><head></head><body></body></html>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)

        guard let ext = try? await manager.installFromDisk(root) else { return record("dnrwriters: the probe installs", false) }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true)
        let ready = { ExtensionProxyBridge.shared.probeReports.contains { $0["where"] as? String == "dnrwriters" } }
        for _ in 0..<100 where !ready() { try? await Task.sleep(for: .milliseconds(100)) }
        guard ready(), let context = ext.contexts[Profile.defaultID] else {
            return record("dnrwriters: the probe's background starts", false)
        }
        let url = context.baseURL.appendingPathComponent("page.html")
        let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
        defer { tabs.close(page) }
        page.load(url)
        for _ in 0..<100 where page.webView.url == nil || page.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        let run = { (js: String) async -> String in
            (try? await page.webView.callAsyncJavaScript(rule + js, contentWorld: .page)) as? String ?? "no reply"
        }
        guard await run("return String(globalThis.__artemisCompatReady === true);") == "true" else {
            return record("dnrwriters: the probe page runs the shim", false)
        }
        let ids = #"const ids = async () => (await dnr.getSessionRules()).map((r) => r.id).sort((a, b) => a - b).join(",");"#

        let write = { (add: Bool) async -> String in
            await run(ids + """
                const mine = Array.from({ length: 20 }, (_, n) => 100 + n);
                const background = chrome.runtime.sendMessage({ ids: mine.map((id) => id + 100), add: \(add) });
                for (const id of mine) await dnr.updateSessionRules(\(add) ? { addRules: [rule(id)] } : { removeRuleIds: [id] });
                await background;
                return ids();
                """)
        }
        // read from the database: a row a lost remove leaves stays in force while the shim reads it as gone
        let rows = { storedRules(of: ext, where: "id >= 2000000000").count }
        let added = await write(true), addedRows = rows()
        let removed = await write(false), removedRows = rows()
        let all = ((100..<120).map(String.init) + (200..<220).map(String.init)).joined(separator: ",")
        record("dnrwriters: session rules a page and the background write at once all land, and all their removes stick",
            added == all && addedRows == 40 && removed.isEmpty && removedRows == 0,
            "read \(added), \(addedRows) stored; after the removes read \(removed), \(removedRows) stored")

        // a turn taken and never given back, as by a page closed mid-write
        _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "rules.lock"], for: context)
        let waited = await run(ids + #"""
            const start = Date.now();
            await dnr.updateSessionRules({ addRules: [rule(301), rule(302), rule(303)] });
            return JSON.stringify([Date.now() - start, await ids()]);
            """#)
        let parts = (try? JSONSerialization.jsonObject(with: Data(waited.utf8))) as? [Any]
        let millis = parts?.first as? Int ?? -1
        let stored = rows()
        record("dnrwriters: a writer whose turn was never given back waits out the 30 s drop, no longer, and lands whole",
            (25_000...33_000).contains(millis) && parts?.last as? String == "301,302,303" && stored == 3, "\(waited), \(stored) stored")

        let bridge = ExtensionAPIBridge.shared
        let kept = await bridge.handle(["artemisCompat": "rules.lock"], for: context)?["turn"] as? Int ?? -1
        let keeper = Task { @MainActor in
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(10))
                _ = await bridge.handle(["artemisCompat": "rules.keep", "turn": kept], for: context)
            }
            _ = await bridge.handle(["artemisCompat": "rules.unlock", "turn": kept], for: context)
        }
        let next = await run(ids + #"""
            const start = Date.now();
            await dnr.updateSessionRules({ addRules: [rule(304)] });
            return JSON.stringify([Date.now() - start, await ids()]);
            """#)
        await keeper.value
        let nextParts = (try? JSONSerialization.jsonObject(with: Data(next.utf8))) as? [Any]
        let nextStored = rows()
        record("dnrwriters: a writer that keeps its turn past 30 s keeps it, and the next writer lands whole once it is given back",
            (38_000...46_000).contains(nextParts?.first as? Int ?? -1) && nextParts?.last as? String == "301,302,303,304"
                && nextStored == 4, "\(next), \(nextStored) stored")

        manager.setEnabled(ext, false)
        for _ in 0..<100 where context.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let late = await bridge.handle(["artemisCompat": "rules.lock"], for: context)
        record("dnrwriters: a context unloaded before it asks for a turn is given none",
            !context.isLoaded && late?["turn"] == nil, "\(String(describing: late))")
    }
}
#endif
