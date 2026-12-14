// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit

extension SelfTest {
    private static let coldOpenKey = "selftestColdOpen"
    private static var launchOpen: (task: Task<(ms: Int, url: URL)?, Never>, socket: Int32)?
    private static var launchWasDefault = false, launchWindows: [String] = []

    /// at the end of launch, under `coldopen`: Shortcuts' Open URL, timed from then until its tab is in a window
    static func openAtLaunch(isDefault: Bool) {
        let phase = UserDefaults.standard.integer(forKey: coldOpenKey)
        guard groups.contains("coldopen"), phase != 3,
            let server = serveFiles(["/coldopen.html": Data("<title>Cold Open</title>cold open".utf8)])
        else { return }
        launchWasDefault = isDefault
        launchWindows = NSApp.windows.compactMap(\.identifier?.rawValue)
        let url = URL(string: "http://127.0.0.1:\(server.port)/coldopen.html")!
        let start = ContinuousClock.now
        let task = Task { () -> (ms: Int, url: URL)? in
            // just before the launch's 1.5 s fallback window
            if phase == 1 { try? await Task.sleep(for: .milliseconds(1400)) }
            let intent = OpenURLIntent()
            intent.url = url
            intent.newWindow = false
            guard (try? await intent.perform()) != nil else { return nil }
            return (Int((ContinuousClock.now - start) / .milliseconds(1)), url)
        }
        launchOpen = (task, server.socket)
    }

    /// only when named, over five launches the driving script makes: two with no open-app event (Open URL at launch
    /// end, then just before the fallback window), a default one, one that leaves two windows and is killed, and one
    /// with no open-app event that restores them
    static func testColdOpen(manager: TabManager) async {
        let defaults = UserDefaults.standard, phase = defaults.integer(forKey: coldOpenKey)
        defaults.set(phase + 1, forKey: coldOpenKey)
        let windows = BrowserWindows.shared
        if phase == 3 {
            guard let other = await Scripting.openWindow(incognito: false) else {
                return record("cold open: a second window opens to be restored", false)
            }
            other.saveNow()
            try? await Task.sleep(for: .seconds(1))
            emit("cold open: two windows left open for the relaunch")
            // the quit keeps the windows only with NSQuitAlwaysKeepsWindows set before this launch, as the script does
            NSApp.terminate(nil)
            while true { try? await Task.sleep(for: .seconds(1)) }
        }
        for _ in 0..<100 where launchOpen == nil { try? await Task.sleep(for: .milliseconds(50)) }
        let opened = await launchOpen?.task.value
        if let socket = launchOpen?.socket { close(socket) }
        // past the launch's fallback window, so one it adds is counted
        try? await Task.sleep(for: .seconds(2))
        let count = windows.mainManagers.count
        let shown = opened.map { opened in windows.mainManagers.contains { $0.selectedTab?.url == opened.url } } ?? false
        let browsersAtLaunch = launchWindows.filter { $0.hasPrefix("\(ArtemisApp.browserWindowID)-") }.count
        let detail = "\(opened.map { "\($0.ms) ms" } ?? "no tab"), \(count) window(s), default launch \(launchWasDefault)"
            + ", windows at launch end [\(launchWindows.joined(separator: " "))]"
        switch phase {
        case 0:
            record(
                "cold open: Open URL on a launch that opens no window has its tab in one within 1.2 s",
                !launchWasDefault && (opened?.ms ?? .max) < 1200 && count == 1 && shown, detail)
        case 1:
            record(
                "cold open: Open URL just before the launch's fallback window opens adds no window",
                !launchWasDefault && count == 1 && shown, detail)
        case 2:
            record("cold open: Open URL on a default launch adds no window", launchWasDefault && count == 1 && shown, detail)
        default:
            defaults.removeObject(forKey: coldOpenKey)
            record(
                "cold open: Open URL on a launch restoring two windows opens in one and adds none",
                !launchWasDefault && browsersAtLaunch == 2 && count == 2 && shown, detail)
            for window in windows.mainManagers where window !== manager { windows.window(of: window)?.close() }
        }
    }
}
#endif
