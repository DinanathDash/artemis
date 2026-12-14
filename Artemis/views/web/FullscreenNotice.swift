// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// names the site that took the whole screen, from a window of the app's above WebKit's:
/// the page draws what it likes under it but can't cover, click or dismiss it
enum FullscreenNotice {
    private static var panel: NSPanel?
    private static weak var owner: BrowserTab?
    private static var dismissal: Task<Void, Never>?

    /// each entry shows it afresh; the owner's leaving takes it down
    static func update(for tab: BrowserTab) {
        let entered = tab.webView.fullscreenState == .inFullscreen
        guard entered || owner === tab else { return }
        hide()
        guard entered, let window = tab.webView.window else { return }
        let site = UrlField.displayText(for: tab)
        let named = site == UrlField.displayText(for: nil) ? "This page" : site
        let notice = Notice(text: "\(named) is full screen. Press Esc to exit.")
        let measure = NSHostingController(rootView: notice)
        let line = measure.sizeThatFits(in: NSSize(width: 10_000, height: 10_000))
        let size = measure.sizeThatFits(in: NSSize(width: min(line.width, 592), height: 400))
        let shown = NSPanel(
            contentRect: NSRect(
                x: window.frame.midX - size.width / 2, y: window.frame.maxY - size.height - 24,
                width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.isOpaque = false
        shown.backgroundColor = .clear
        shown.ignoresMouseEvents = true
        shown.animationBehavior = .none
        let host = NSHostingView(rootView: notice)
        host.sizingOptions = []
        shown.contentView = host
        window.addChildWindow(shown, ordered: .above)
        panel = shown
        owner = tab
        dismissal = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, panel === shown { hide() }
        }
    }

    private static func hide() {
        dismissal?.cancel()
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
    }
}

private struct Notice: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
    }
}
