// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// AppKit persists expanded open/save panel sizes under `NSNavPanelExpandedSizeFor…` in
/// `UserDefaults.standard`; if one panel is ever stretched or tiled to screen width, every later
/// panel across the app opens at that width. Clamping those keys and disallowing window tiling
/// keeps every file picker at normal dialog proportions.
@MainActor
enum FilePanel {
    nonisolated static let openSizeKey = "NSNavPanelExpandedSizeForOpenMode"
    nonisolated static let saveSizeKey = "NSNavPanelExpandedSizeForSaveMode"
    static let defaultExpandedSize = NSSize(width: 880, height: 448)
    static let maxExpandedWidth: CGFloat = 1200
    static let maxExpandedHeight: CGFloat = 760

    static func open() -> NSOpenPanel {
        clampStoredSizes(for: [openSizeKey])
        return configure(NSOpenPanel())
    }

    static func save() -> NSSavePanel {
        clampStoredSizes(for: [saveSizeKey])
        return configure(NSSavePanel())
    }

    static func clampStoredSizes(
        in defaults: UserDefaults = .standard,
        screenFrame: NSRect? = nil,
        for keys: [String] = [openSizeKey, saveSizeKey]
    ) {
        var bounds: (width: CGFloat, height: CGFloat)?
        let fallback = NSStringFromSize(defaultExpandedSize)
        for key in keys {
            guard let raw = defaults.string(forKey: key) else { continue }
            let cap =
                bounds
                ?? {
                    let frame = screenFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
                    let computed = (
                        width: min(maxExpandedWidth, (frame?.width ?? 1440) * 0.85),
                        height: min(maxExpandedHeight, (frame?.height ?? 900) * 0.85)
                    )
                    bounds = computed
                    return computed
                }()
            let size = NSSizeFromString(raw)
            let invalid =
                !size.width.isFinite || !size.height.isFinite
                || size.width <= 0 || size.height <= 0
                || size.width > cap.width || size.height > cap.height
            if invalid {
                defaults.set(fallback, forKey: key)
            }
        }
    }

    private static func configure<Panel: NSSavePanel>(_ panel: Panel) -> Panel {
        panel.collectionBehavior.insert(.fullScreenDisallowsTiling)
        return panel
    }
}
