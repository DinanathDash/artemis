// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// opens an independent normal window with its own local space, never
/// duplicating another window's tabs or spaces
@MainActor
enum BlankWindow {
    static let id = "blank"

    /// the space whose profile and appearance the next window starts with
    fileprivate static var pendingTemplateID: Space.ID?

    static func open(_ opener: OpenWindowAction, like space: Space? = nil) {
        pendingTemplateID = space?.id
        opener(id: id)
    }
}

/// one blank normal window: its own manager over a persistent-profile local
/// space, never restored across launches
struct BlankWindowRoot: View {
    @State private var box = BlankManagerBox()

    var body: some View {
        let manager = box.resolve()
        MainView()
            .environment(manager)
            .environment(manager.tooltipState)
            .background(WindowBinder(manager: manager))
    }
}

@MainActor
private final class BlankManagerBox {
    private var manager: TabManager?

    func resolve() -> TabManager {
        if let manager { return manager }
        let core = BrowserCore.shared
        let template = core.spaces.first { $0.id == BlankWindow.pendingTemplateID }
            ?? core.spaces.first { $0.id == core.persistedSpaceID }
            ?? core.spaces.first
        BlankWindow.pendingTemplateID = nil
        let made = TabManager(core: core, kind: .main, local: true, template: template)
        made.isCommandBarVisible = true
        manager = made
        return made
    }
}
