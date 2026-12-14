// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// main navigation controls: `back`, `forward` and `refresh`/`stop`
///
/// in compact mode (narrow sidebar) the reload button becomes a … menu
/// holding both reload and the sidebar toggle
struct NavigationControls: View {
    @Environment(TabManager.self) private var tabManager
    var isCompact = false
    var onToggleSidebar: (() -> Void)? = nil
    @State private var backMenu = HistoryMenu(forward: false)
    @State private var forwardMenu = HistoryMenu(forward: true)

    var body: some View {
        let tab = tabManager.unlockedContentTab
        let canGoForward = tab?.canGoForward == true

        // back and forward share one capsule; forward only exists while there
        // is somewhere to go, and grows out of back rather than popping in
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                back(tab)
                forward(tab)
                    .opacity(canGoForward ? 1 : 0)
                    .scaleEffect(canGoForward ? 1 : 0.4)
                    .frame(width: canGoForward ? SidebarMetrics.glassSide : 0)
            }
            .clipShape(.capsule)
            .chromeGlass(in: .capsule, interactive: true)
            .animation(Motion.pop, value: canGoForward)
            trailing(tab)
        }
    }

    private func back(_ tab: BrowserTab?) -> some View {
        HoverIconButton(
            "chevron.left", size: 14, weight: .semibold, boxSize: SidebarMetrics.glassSide,
            enabled: tab?.canGoBack == true
        ) {
            if !backMenu.takeHeld() { tab?.goBack() }
        }
        .historyMenu(backMenu, tab: tab)
        .tooltip("Back", keys: ["⌘", "["])
    }

    private func forward(_ tab: BrowserTab?) -> some View {
        HoverIconButton(
            "chevron.right", size: 14, weight: .semibold, boxSize: SidebarMetrics.glassSide,
            enabled: tab?.canGoForward == true
        ) {
            if !forwardMenu.takeHeld() { tab?.goForward() }
        }
        .historyMenu(forwardMenu, tab: tab)
        .tooltip("Forward", keys: ["⌘", "]"])
    }

    @ViewBuilder
    private func trailing(_ tab: BrowserTab?) -> some View {
        if isCompact {
            // not a SwiftUI Menu, which swallows the pointer tracking hover and the tooltip need
            HoverIconButton("ellipsis", standalone: true) {
                NativeMenu.popUp([
                    (tab?.isLoading == true ? "Stop" : "Reload Page", tab?.url == nil ? nil : { reloadOrStop(tab) }),
                    (tabManager.sidebarToggleTitle, { onToggleSidebar?() }),
                ])
            }
            .tooltip("More")
        } else if let tab, tab.isDevPage {
            HStack(spacing: 0) {
                reloadButton(tab, standalone: false)
                HoverIconButton("chevron.down", size: 9, weight: .heavy, boxSize: SidebarMetrics.glassSide) {
                    NativeMenu.popUp([
                        ("Reload", { tab.reload() }),
                        ("Reload From Origin", { tab.reloadFromOrigin() }),
                        ("Clear Site Data and Reload", {
                            Task { await SiteSettingsPanel.clear(WKWebsiteDataStore.allWebsiteDataTypes(), of: tab) }
                        }),
                    ])
                }
                .frame(width: SidebarMetrics.glassSide / 2)
                .tooltip("Reload Options")
                .accessibilityLabel("Reload Options")
            }
            .padding(.trailing, 4)
            .clipShape(.capsule)
            .chromeGlass(in: .capsule, interactive: true)
        } else {
            reloadButton(tab, standalone: true)
        }
    }

    /// ⌘R reloads; stopping has no shortcut
    private func reloadButton(_ tab: BrowserTab?, standalone: Bool) -> some View {
        let loading = tab?.isLoading == true
        return HoverIconButton(
            loading ? "xmark" : "arrow.clockwise", size: loading ? 12 : 14,
            boxSize: standalone ? 28 : SidebarMetrics.glassSide, enabled: tab?.url != nil, standalone: standalone
        ) {
            reloadOrStop(tab)
        }
        .tooltip(loading ? "Stop loading" : "Reload", keys: loading ? [] : ["⌘", "R"])
    }

    private func reloadOrStop(_ tab: BrowserTab?) {
        if tab?.isLoading == true {
            tab?.stopLoading()
        } else {
            tab?.reload()
        }
    }
}

/// sidebar icon button: glyph in the shared chrome face (see `ChromeButtonFace`)
struct HoverIconButton<Icon: View>: View {
    private let size: CGFloat
    private let weight: Font.Weight
    private let boxSize: CGFloat
    private let enabled: Bool
    private let standalone: Bool
    private let inRow: Bool
    private let action: () -> Void
    private let icon: Icon
    @State private var isHovering = false

    init(
        size: CGFloat = 13,
        weight: Font.Weight = .bold,
        boxSize: CGFloat = 28,
        enabled: Bool = true,
        standalone: Bool = false,
        inRow: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.size = size
        self.weight = weight
        self.boxSize = boxSize
        self.enabled = enabled
        self.standalone = standalone
        self.inRow = inRow
        self.action = action
        self.icon = icon()
    }

    init(
        _ systemName: String,
        size: CGFloat = 13,
        weight: Font.Weight = .bold,
        boxSize: CGFloat = 28,
        enabled: Bool = true,
        standalone: Bool = false,
        inRow: Bool = false,
        action: @escaping () -> Void
    ) where Icon == Image {
        self.init(
            size: size, weight: weight, boxSize: boxSize, enabled: enabled, standalone: standalone, inRow: inRow,
            action: action
        ) {
            Image(systemName: systemName)
        }
    }

    var body: some View {
        Button(action: action) {
            icon
                .font(.system(size: size, weight: weight))
                .modifier(ChromeButtonFace(
                    isHovering: isHovering, enabled: enabled, standalone: standalone, boxSize: boxSize, inRow: inRow))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering in
            isHovering = hovering && enabled
        }
    }
}

/// "–" and "✕" as two bars sized for a 13pt semibold glyph: stacked flat they
/// read as the minus, turned ±45° they cross. one path, so where they overlap takes the ink once
struct MinusCrossGlyph: View {
    let isCross: Bool

    var body: some View {
        Bars(angle: isCross ? .pi / 4 : 0, length: isCross ? 11.5 : 9.5)
            .frame(width: 12, height: 1.75)
            .animation(Motion.pop, value: isCross)
    }

    private struct Bars: Shape {
        var angle: CGFloat
        var length: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(angle, length) }
            set { (angle, length) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            let bar = Capsule().path(in: CGRect(x: rect.midX - length / 2, y: rect.minY, width: length, height: rect.height))
            var path = Path()
            for turn in [angle, -angle] {
                path.addPath(bar.applying(
                    CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: turn).translatedBy(x: -rect.midX, y: -rect.midY)))
            }
            return path
        }
    }
}
