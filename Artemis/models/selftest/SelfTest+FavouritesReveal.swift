// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import WebKit

extension SelfTest {
    /// between a space whose profile has favourites and one whose profile has none, the
    /// favourites grow and shrink with the strip and the tab list moves with them.
    /// the strip is driven as the sidebar's swipe drives it: by hand, then settled
    static func testFavouritesReveal(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        func scrollViews(_ view: NSView) -> [NSView] {
            (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews)
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView
        else { return record("favourites reveal: the window is up", false) }
        /// the tab list's top edge in window points, origin bottom-left
        func listTop() -> CGFloat {
            guard let host = sidebarHost(in: content) else { return 0 }
            return scrollViews(host).filter { $0.bounds.height > 40 }.map { $0.convert($0.bounds, to: nil).maxY }.max() ?? 0
        }
        let before = manager.sessionSnapshot()
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let bare = manager.createProfile(name: "SelfTest Reveal", icon: "star")
        let other = manager.createSpace(name: "Reveal Bare", icon: "star", appearance: manager.currentSpace.appearance, profileID: bare.id)
        // the new space's tab opened the command bar, which a space switch leaves open
        manager.isCommandBarVisible = false
        let index = manager.spaces.count - 1
        let favoured = manager.spaces[index - 1]
        defer {
            manager.deleteSpace(other)
            manager.deleteProfile(bare)
            SessionStore.save(before)
            manager.reloadFromDisk()
            manager.isSidebarCollapsed = wasCollapsed
        }
        func land(on space: Space) async {
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(700))
        }
        await land(on: favoured)
        if manager.essentials.isEmpty {
            let home = URL(string: "https://reveal.selftest.example/")!
            let tab = manager.newTab(url: nil, select: false)
            tab.webView.loadHTMLString("<html><title>Reveal</title><body>r</body></html>", baseURL: home)
            await settle { tab.url == home && !tab.isLoading }
            manager.toggleEssential(tab)
            try? await Task.sleep(for: .milliseconds(500))
        }
        let full = listTop()
        await land(on: other)
        let none = listTop()
        let half = (full + none) / 2
        func near(_ top: CGFloat, _ target: CGFloat) -> Bool { abs(top - target) < abs(none - full) * 0.2 }
        /// frames sampled strictly between two tops while `change` plays out
        func framesBetween(_ start: CGFloat, _ end: CGFloat, _ change: () -> Void) async -> Int {
            change()
            var between = 0
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(10))
                let top = listTop()
                if top > min(start, end) + 2 && top < max(start, end) - 2 { between += 1 }
            }
            try? await Task.sleep(for: .milliseconds(300))
            return between
        }
        func drag(from slot: Int, toward next: Int) async -> CGFloat {
            manager.spacePagePosition = Double(slot + next) / 2
            manager.backdropPosition = Double(slot + next) / 2
            try? await Task.sleep(for: .milliseconds(300))
            return listTop()
        }
        func release(to slot: Int) {
            withAnimation(Motion.spaceColorSettle) { manager.backdropPosition = Double(slot) }
            withAnimation(Motion.carousel) { manager.spacePagePosition = Double(slot) }
        }
        /// the swipe's end: the model catches up once the strip is at rest
        func commit(_ space: Space) async -> CGFloat {
            let top = listTop()
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(300))
            return listTop() - top
        }

        let growing = await drag(from: index, toward: index - 1)
        let grown = await framesBetween(half, full) { release(to: index - 1) }
        let jumpIn = await commit(favoured)
        let shrinking = await drag(from: index - 1, toward: index)
        let shrunk = await framesBetween(half, none) { release(to: index) }
        let jumpOut = await commit(other)
        record(
            "favourites reveal: halfway through a swipe they are half grown either way, the tabs below with them",
            none - full > 20 && near(growing, half) && near(shrinking, half),
            "tab list top \(full) with favourites, \(none) without, \(growing) swiping in, \(shrinking) swiping out")
        record(
            "favourites reveal: a released swipe carries them the rest of the way, and its end moves nothing",
            grown >= 2 && shrunk >= 2 && abs(jumpIn) < 1 && abs(jumpOut) < 1,
            "frames between: \(grown) in, \(shrunk) out; moved at the end \(jumpIn) in, \(jumpOut) out")

        _ = await drag(from: index, toward: index - 1)
        let backOut = await framesBetween(half, none) { release(to: index) }
        let restNone = listTop()
        await land(on: favoured)
        _ = await drag(from: index - 1, toward: index)
        let backIn = await framesBetween(half, full) { release(to: index - 1) }
        let restFull = listTop()
        record(
            "favourites reveal: a swipe let go short takes them back the way they came",
            backOut >= 2 && backIn >= 2 && abs(restNone - none) < 1 && abs(restFull - full) < 1,
            "frames between: \(backOut) back out, \(backIn) back in; rests at \(restNone) for \(none), \(restFull) for \(full)")

        let out = await framesBetween(full, none) { manager.selectSpace(other) }
        let back = await framesBetween(none, full) { manager.selectSpace(favoured) }
        let rest = listTop()
        record(
            "favourites reveal: a switch by click or shortcut grows and shrinks them through its glide",
            out >= 2 && back >= 2 && abs(rest - full) < 1,
            "frames between: \(out) out, \(back) back; rests at \(rest) for \(full)")
    }
}
#endif
