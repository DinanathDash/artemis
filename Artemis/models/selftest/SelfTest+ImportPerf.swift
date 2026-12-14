// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// only when named: a Chrome profile the size of a heavy user's, imported whole into a scratch profile,
    /// emitting the look for browsers, the import's time and the longest main-thread stall by the steps it spans
    static func testImportPerf(manager: TabManager) async {
        let files = FileManager.default, clock = ContinuousClock()
        let home = files.temporaryDirectory.appending(path: "importperf-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let chrome = home.appending(path: "Library/Application Support/Google/Chrome")
        try? files.createDirectory(at: chrome.appending(path: "Default"), withIntermediateDirectories: true)
        try? Data(#"{"profile":{"info_cache":{"Default":{"name":"Heavy"}}}}"#.utf8).write(to: chrome.appending(path: "Local State"))
        let rows = 100_000
        sqlite(
            chrome.appending(path: "Default/History"),
            """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER,
              last_visit_time INTEGER, hidden INTEGER);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(rows))
            INSERT INTO urls SELECT i, 'https://site' || (i % 3000) || '.example/page/' || i, 'Page ' || i,
              1 + i % 7, i % 3, 13400000000000000 + i * 1000000, 0 FROM n;
            """)
        let folders = (0..<40).map { f -> [String: Any] in
            let marks = (0..<50).map { ["type": "url", "name": "Mark \(f)-\($0)", "url": "https://mark\(f).example/\($0)"] }
            return ["type": "folder", "name": "Folder \(f)", "children": marks]
        }
        let roots: [String: Any] = ["roots": ["bookmark_bar": ["type": "folder", "children": folders]]]
        try? JSONSerialization.data(withJSONObject: roots).write(to: chrome.appending(path: "Default/Bookmarks"))

        let looked = clock.now
        let found = await Task.detached { Importers.detect(home: home) }.value
        let look = clock.now - looked
        guard let source = found.first(where: { $0.name == "Chrome" }) else {
            return record("import perf: the heavy Chrome fixture is found", false, home.path)
        }
        let (profile, drop) = scratch(manager, "Import Perf")
        defer { drop() }
        let model = ImportModel(browsers: [source])
        model.choose(source)
        model.selection = Set(model.available).intersection([.history, .bookmarks])
        for each in source.profiles { model.destinations[each.id] = profile.id }

        // a 5 ms main-actor tick: a gap past it is a stall, named by the steps shown as it began and ended;
        // steps set and left within one main-thread stretch never show
        func step() -> String { if case .working(let name) = model.phase { name } else { "\(model.phase)".prefix(12).description } }
        let beat = Task { @MainActor () -> [String: Duration] in
            var worst: [String: Duration] = [:]
            var last = clock.now
            while !Task.isCancelled {
                let began = step()
                try? await Task.sleep(for: .milliseconds(5))
                let now = clock.now, ended = step()
                let key = began == ended ? began : "\(began) to \(ended)"
                worst[key] = max(worst[key] ?? .zero, now - last - .milliseconds(5))
                last = now
            }
            return worst
        }
        let started = clock.now
        model.run(into: manager)
        await settle(.seconds(180)) {
            if case .working = model.phase { return false }
            return true
        }
        let took = clock.now - started
        // a stalled import must not land in the default profile once the scratch one is dropped
        if case .working = model.phase {
            model.stop()
            await settle(.seconds(60)) { if case .working = model.phase { false } else { true } }
        }
        beat.cancel()
        let stalls = await beat.value
        let ms = { (d: Duration) in Int(d / .milliseconds(1)) }
        let lines = if case .done(let lines) = model.phase { lines } else { [ImportModel.Line]() }
        let steps = stalls.sorted { $0.value > $1.value }.map { "\($0.key) \(ms($0.value)) ms" }.joined(separator: ", ")
        emit(
            "import perf: look \(ms(look)) ms, import \(ms(took)) ms for a \(rows)-row History (the newest \(Importers.historyLimit) read)"
                + " and 2000 bookmarks; longest stall by step: \(steps)")
        record(
            "import perf: a heavy Chrome profile imports its history and bookmarks",
            lines.contains { if case .ok(let text) = $0 { text.hasSuffix("of history") } else { false } },
            "\(lines)")
    }
}
#endif
