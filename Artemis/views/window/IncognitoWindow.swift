// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// opens an incognito window from anywhere; each browses in a jar of its own that
/// goes when it closes
@MainActor
enum IncognitoWindow {
    static let id = "incognito"

    /// the scene opener, captured from the first browser window that appears
    static var openWindow: OpenWindowAction?
    /// queued open requests in call order so rapid opens never overwrite each other
    fileprivate static var pendingRequests: [(url: URL?, parent: Profile.ID?)] = []
    private static var forwardingMenuOpen = false

    /// `opener` is the menu's own, which works before any browser window has appeared
    static func open(_ opener: OpenWindowAction? = nil, url: URL? = nil, parent: Profile.ID? = nil) {
        let queued = !forwardingMenuOpen
        if queued {
            pendingRequests.append((url, parent ?? BrowserWindows.shared.browserScope?.currentProfile.id))
        }
        guard let opener = opener ?? openWindow else {
            forwardingMenuOpen = true
            let sent = chooseNewWindowItem(.incognito)
            forwardingMenuOpen = false
            if !sent, queued, !pendingRequests.isEmpty { pendingRequests.removeLast() }
            return
        }
        opener(id: id)
    }

    /// the File menu's item for `command`, found by its title since its key can be rebound or removed
    @discardableResult
    static func chooseNewWindowItem(_ command: ShortcutCommand) -> Bool {
        let items = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
        guard let item = items.first(where: { $0.title == command.title }), let action = item.action else { return false }
        NSApp.sendAction(action, to: item.target, from: item)
        if command == .newWindow { BrowserWindows.shared.browserWindowAsked = true }
        return true
    }
}

/// one incognito window: its own manager over one private space, never in the
/// shared spaces and never restored
struct IncognitoWindowRoot: View {
    @State private var box = IncognitoManagerBox()

    var body: some View {
        let manager = box.resolve()
        MainView()
            .environment(manager)
            .environment(manager.tooltipState)
            .background(WindowBinder(manager: manager))
    }
}

@MainActor
private final class IncognitoManagerBox {
    private var manager: TabManager?

    func resolve() -> TabManager {
        if let manager { return manager }
        let core = BrowserCore.shared
        let made = TabManager(core: core, kind: .incognito)
        let request = IncognitoWindow.pendingRequests.isEmpty ? nil : IncognitoWindow.pendingRequests.removeFirst()
        made.openIncognitoSpace(
            parent: core.profile(request?.parent) ?? core.defaultProfile)
        if let url = request?.url {
            made.newTab(url: url, select: true)
        }
        manager = made
        return made
    }
}
