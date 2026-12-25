// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// which bottom corner of the page the hovered-link capsule rests in
enum LinkHoverCorner: String, CaseIterable, Identifiable {
    case bottomLeft, bottomRight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        }
    }

    var alignment: Alignment {
        switch self {
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }

    static let storageKey = "linkHoverCorner"
}

/// the status-style capsule that floats at the bottom of the content while the
/// cursor is over a link, showing where it points. holding a link modifier flips
/// it to where that click would open ("Open … in Peek", "… in Split View", …)
struct LinkHoverCapsule: View {
    @Environment(TabManager.self) private var tabManager
    @AppStorage(LinkHoverCorner.storageKey) private var cornerRaw = LinkHoverCorner.bottomLeft.rawValue
    @State private var click: LinkClick?
    @State private var flagsMonitor: Any?
    @State private var moveMonitor: Any?
    @State private var card: CGRect = .zero
    @State private var size: CGSize = .zero

    private var homeCorner: LinkHoverCorner { LinkHoverCorner(rawValue: cornerRaw) ?? .bottomLeft }

    var body: some View {
        Group {
            if let url = tabManager.hoveredLinkURL {
                capsule(for: url)
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                    .id(isRight)
                    .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: tabManager.hoveredLinkURL)
        .animation(Motion.quick, value: click)
        .animation(Motion.quick, value: isRight)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isRight ? .bottomTrailing : .bottomLeading)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { card = $0 }
        .allowsHitTesting(false)
        // part of the page, which is never mirrored
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: tabManager.hoveredLinkURL != nil, initial: true) { _, hovering in
            if hovering { startMoveMonitor() } else { stopMoveMonitor() }
        }
        .onChange(of: tabManager.onScreenTabIDs) { tabManager.dropStaleHoveredLink() }
        .onAppear { startFlagsMonitor() }
        .onDisappear {
            stopFlagsMonitor()
            stopMoveMonitor()
        }
    }

    /// rests in `homeCorner`; flips to the opposite corner while the last pointer written lies on its capsule
    private var isRight: Bool {
        let dodged = tabManager.hoveredLinkPointer.map { Self.dodged($0, size: size, card: card, from: homeCorner) } ?? false
        return homeCorner == .bottomRight ? !dodged : dodged
    }

    /// `pointer` is within 24pt of `corner`'s capsule, and the opposite corner's is not as close
    static func dodged(_ pointer: CGPoint, size: CGSize, card: CGRect, from corner: LinkHoverCorner = .bottomLeft) -> Bool {
        guard pointer.y > card.maxY - size.height - 36 else { return false }
        switch corner {
        case .bottomLeft:
            return pointer.x < card.minX + size.width + 36 && pointer.x <= card.maxX - size.width - 36
        case .bottomRight:
            return pointer.x > card.maxX - size.width - 36 && pointer.x >= card.minX + size.width + 36
        }
    }

    /// the page reports a link once, as the pointer enters it: this follows the pointer along it.
    /// a moved event that names no window carries a screen point. a modifier released unheard
    /// (in another app, say) leaves `click` stale, so the keys held now are read here too
    private func startMoveMonitor() {
        stopMoveMonitor()
        Self.refresh($click, NSEvent.modifierFlags)
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) {
            [weak tabManager, click = $click, size = $size, card = $card, corner = $cornerRaw] event in
            guard let tabManager, !tabManager.hasPointerLock else { return event }
            Self.refresh(click, event.modifierFlags)
            if let window = BrowserWindows.shared.window(of: tabManager),
                event.window == nil || event.window === window
            {
                let at = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
                let pointer = CGPoint(x: at.x, y: (window.contentView?.bounds.height ?? 0) - at.y)
                let home = LinkHoverCorner(rawValue: corner.wrappedValue) ?? .bottomLeft
                let capsuleSize = size.wrappedValue, cardFrame = card.wrappedValue
                let isDodged = Self.dodged(pointer, size: capsuleSize, card: cardFrame, from: home)
                let wasDodged = tabManager.hoveredLinkPointer.map {
                    Self.dodged($0, size: capsuleSize, card: cardFrame, from: home)
                } ?? false
                if isDodged != wasDodged {
                    tabManager.hoveredLinkPointer = pointer
                }
            }
            return event
        }
    }

    private func stopMoveMonitor() {
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
    }

    private func capsule(for url: URL) -> some View {
        label(for: url)
            .font(.subheadline)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
            // pre-trimmed label, so the capsule hugs its text and never overflows
            .fixedSize()
    }

    /// a modified click's site is drawn at full strength, so the place it opens stands out
    private func label(for url: URL) -> Text {
        let isPrivate = tabManager.displayedContentTab?.isPrivate == true
        let place: String
        switch click.flatMap({ tabManager.destination(of: $0, isPrivate: isPrivate) }) {
        case .peek: place = "in Peek"
        case .backgroundTab: place = "in a Background Tab"
        case .foregroundTab: place = "in a New Tab"
        case .split: place = "in Split View"
        case .scout: place = "in Scout"
        case nil: return Text(verbatim: Self.trimmed(url))
        }
        let host = Text(verbatim: url.host() ?? Self.trimmed(url)).foregroundStyle(.primary)
        return Text("Open \(host) \(place)")
    }

    /// a tidy, length-capped form of the url: drop the scheme and any user and password, ellipsise the middle
    static func trimmed(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.user = nil
        parts?.password = nil
        var text = parts?.string ?? url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        let max = 90
        guard text.count > max else { return text }
        let head = text.prefix(max / 2 - 1)
        let tail = text.suffix(max / 2 - 1)
        return "\(head)…\(tail)"
    }

    /// watch the modifiers directly — SwiftUI doesn't see them change over a WKWebView
    private func startFlagsMonitor() {
        stopFlagsMonitor()
        Self.refresh($click, NSEvent.modifierFlags)
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) {
            [weak tabManager, click = $click] event in
            guard let tabManager, !tabManager.hasPointerLock, tabManager.hoveredLinkURL != nil else { return event }
            Self.refresh(click, event.modifierFlags)
            return event
        }
    }

    /// monitors hold bindings, never the view: a stopped monitor whose token outlives a
    /// torn-down window would otherwise keep its `TabManager`
    private static func refresh(_ click: Binding<LinkClick?>, _ flags: NSEvent.ModifierFlags) {
        let now = LinkClick.route(flags)
        if click.wrappedValue != now { click.wrappedValue = now }
    }

    private func stopFlagsMonitor() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
    }
}
