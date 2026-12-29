// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// the rim of backdrop between the window's edge and the page card, in points.
/// the card's padding, corner radius, sidebar gap and peek overlay all derive
/// from this one setting; at 0 the page fills the window
enum WindowChrome {
    static let edgeInsetKey = "windowEdgeInset"
    static let escExitsFullScreenKey = "escExitsFullScreen"
    static var escExitsFullScreen: Bool {
        UserDefaults.standard.object(forKey: escExitsFullScreenKey) as? Bool ?? true
    }
    static let sidebarOnRightKey = "sidebarOnRight"
    static var isSidebarOnRight: Bool { UserDefaults.standard.bool(forKey: sidebarOnRightKey) }
    static let tabsOnTopKey = "tabsOnTop"
    /// the Top layout is offered only in Fin's own build; elsewhere a stored Top lays out a sidebar
    nonisolated(unsafe) static var offersTop = Updates.buildChannel == nil
    static func allowsTop(_ stored: Bool) -> Bool { stored && offersTop }
    static var tabLayout: TabLayout {
        TabLayout(onTop: UserDefaults.standard.bool(forKey: tabsOnTopKey), onRight: isSidebarOnRight)
    }
    static let defaultEdgeInset: Double = 10
    static let defaultHoverArea: Double = 16
    /// 0 = full bleed; past ~16 the card starts looking lost on its backdrop
    static let range: ClosedRange<Double> = 0...16

    /// the narrowest grabbable sidebar/page gap; below it the resize strip
    /// moves onto the page's leading edge
    static let minGrabWidth: Double = 6

    /// the corner macOS visibly clips a window to, as the continuous radius nearest it. never read it
    /// from the theme frame's layer, which reports 22 or 0 depending on state
    static let outerWindowRadius: Double = 16.5

    /// the rim at which the card would square off; deliberately past `range`, so
    /// the widest rim still keeps a visible corner
    static let squaringInset: Double = 24

    /// rim 0 returns 0, so the window's own mask gives a flush card the system's rounding, tiled
    /// or not; past that the radius falls linearly from the outer radius to square at `squaringInset`
    static func cardRadius(inset: Double) -> Double {
        guard inset > 0 else { return 0 }
        return outerWindowRadius * (1 - min(inset, squaringInset) / squaringInset)
    }

    /// the corner the card shows: a flush card wears the window's own
    static func visibleRadius(inset: Double) -> Double { inset > 0 ? cardRadius(inset: inset) : outerWindowRadius }

    /// pulls a stored rim back inside `range`
    static func clampStoredEdgeInset() {
        guard let stored = UserDefaults.standard.object(forKey: edgeInsetKey) as? Double,
            !range.contains(stored)
        else { return }
        UserDefaults.standard.set(
            min(max(stored, range.lowerBound), range.upperBound), forKey: edgeInsetKey)
    }

    /// current value, for code outside a `View` (which uses `@AppStorage`)
    static var edgeInset: Double {
        UserDefaults.standard.object(forKey: edgeInsetKey) as? Double ?? defaultEdgeInset
    }

    @MainActor fileprivate static var fullScreenToggleDepths: [ObjectIdentifier: Int] = [:]

    /// Prevents AppKit/SwiftUI from leaving macOS full screen on Esc for browser windows when the user
    /// disabled it, while keeping `toggleFullScreen:` (`🌐 F` / `⌃⌘F`, View menu, green button), websites,
    /// overlays, and HTML5 element full screen working normally.
    @MainActor private static let installEscapeGuardOnce: Void = {
        swizzle(
            NSWindow.self,
            original: #selector(NSResponder.cancelOperation(_:)),
            replacement: #selector(NSWindow.artemis_cancelOperation(_:)))
        swizzle(
            NSWindow.self,
            original: #selector(NSWindow.toggleFullScreen(_:)),
            replacement: #selector(NSWindow.artemis_toggleFullScreen(_:)))
        swizzle(
            NSClassFromString("SwiftUI.AppKitWindow") ?? NSWindow.self,
            original: NSSelectorFromString("exitFullScreenMode:"),
            replacement: #selector(NSWindow.artemis_exitFullScreenMode(_:)))
    }()

    private static func swizzle(_ cls: AnyClass, original originalSel: Selector, replacement replacementSel: Selector) {
        guard let original = class_getInstanceMethod(cls, originalSel),
            let sourceReplacement = class_getInstanceMethod(NSWindow.self, replacementSel)
        else { return }
        // copy onto `cls` when swizzling a subclass so `NSWindow` / `NSResponder` method tables stay untouched
        if cls !== NSWindow.self {
            _ = class_addMethod(
                cls, replacementSel,
                method_getImplementation(sourceReplacement), method_getTypeEncoding(sourceReplacement))
        }
        guard let replacement = class_getInstanceMethod(cls, replacementSel) else { return }
        if class_addMethod(
            cls, originalSel,
            method_getImplementation(replacement), method_getTypeEncoding(replacement))
        {
            class_replaceMethod(
                cls, replacementSel,
                method_getImplementation(original), method_getTypeEncoding(original))
        } else {
            method_exchangeImplementations(original, replacement)
        }
    }

    @MainActor static func installFullScreenEscapeGuard() {
        _ = installEscapeGuardOnce
    }
}

@MainActor
private extension NSWindow {
    var shouldSuppressFullScreenEscape: Bool {
        guard styleMask.contains(.fullScreen),
            attachedSheet == nil,
            !WindowChrome.escExitsFullScreen,
            let manager = BrowserWindows.shared.manager(for: self)
        else { return false }

        func isWebFullScreen(_ tab: BrowserTab?) -> Bool {
            guard let state = tab?.madeWebView?.fullscreenState else { return false }
            return state != .notInFullscreen
        }

        if isWebFullScreen(manager.selectedTab) || isWebFullScreen(manager.peekTab) {
            return false
        }
        if let group = manager.displayedSplitGroup {
            for tab in manager.currentSpace.tabs where group.contains(tab.id) {
                if isWebFullScreen(tab) { return false }
            }
        }
        return true
    }

    @objc func artemis_cancelOperation(_ sender: Any?) {
        if shouldSuppressFullScreenEscape { return }
        artemis_cancelOperation(sender)
    }

    @objc func artemis_toggleFullScreen(_ sender: Any?) {
        guard styleMask.contains(.fullScreen),
            !WindowChrome.escExitsFullScreen,
            BrowserWindows.shared.manager(for: self) != nil
        else {
            artemis_toggleFullScreen(sender)
            return
        }
        let key = ObjectIdentifier(self)
        WindowChrome.fullScreenToggleDepths[key, default: 0] += 1
        defer {
            if let depth = WindowChrome.fullScreenToggleDepths[key], depth > 1 {
                WindowChrome.fullScreenToggleDepths[key] = depth - 1
            } else {
                WindowChrome.fullScreenToggleDepths.removeValue(forKey: key)
            }
        }
        artemis_toggleFullScreen(sender)
    }

    @objc func artemis_exitFullScreenMode(_ sender: Any?) {
        if WindowChrome.fullScreenToggleDepths[ObjectIdentifier(self)] == nil,
            shouldSuppressFullScreenEscape
        {
            return
        }
        artemis_exitFullScreenMode(sender)
    }
}

/// Top keeps `sidebarOnRight`, which then names the side the sidebar drawer opens from
enum TabLayout: String, CaseIterable {
    case left, right, top

    init(onTop: Bool, onRight: Bool) { self = WindowChrome.allowsTop(onTop) ? .top : onRight ? .right : .left }

    static var offered: [TabLayout] { WindowChrome.offersTop ? allCases : [.left, .right] }

    var title: String { rawValue.capitalized }

    static func binding(onTop: Binding<Bool>, onRight: Binding<Bool>) -> Binding<TabLayout> {
        Binding(
            get: { TabLayout(onTop: onTop.wrappedValue, onRight: onRight.wrappedValue) },
            set: { layout in
                onTop.wrappedValue = layout == .top
                if layout != .top { onRight.wrappedValue = layout == .right }
            })
    }
}
