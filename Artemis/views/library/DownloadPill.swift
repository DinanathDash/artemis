// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the sidebar footer's view of downloads under way: the newest one, or a count,
/// with its progress along the bottom. Finished, a click opens the file (⌘-click
/// shows it in Finder) and a drag carries it out; when several are on the shelf,
/// clicking opens a list showing each item's own progress, speed, and cancel control.
struct DownloadPill: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    /// where a new download's flight ends, when no Library button is on screen
    var isLanding = false
    @State private var isHovering = false
    @State private var isShowingList = false
    private var downloads: DownloadManager { .shared }

    var body: some View {
        if let item = downloads.shelf.first {
            let many = downloads.shelf.count > 1
            // with several on the shelf the ✕ only clears what has stopped; running ones
            // can each be cancelled from the list popover or Library › Downloads
            let cancels = !many && item.state == .downloading
            let clears = many ? downloads.shelf.contains { $0.state != .downloading } : item.state == .failed
            let downloading = downloads.shelf.contains { $0.state == .downloading }
            let detail = downloading ? (many ? downloads.detailText : item.detailText) : ""
            Button { act(on: item, many: many) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        symbol(for: item)
                        Text(many ? "\(downloads.shelf.count) downloads" : label(for: item))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if isHovering, cancels || clears {
                            Button { dismiss(item, many: many) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .frame(width: 16, height: 16)
                                    .contentShape(.circle)
                            }
                            .buttonStyle(.plain)
                            .tooltip(cancels ? "Cancel" : "Dismiss")
                        } else {
                            Text(status(for: item, many: many))
                                .monospacedDigit()
                                .foregroundStyle(ink.opacity(0.6))
                        }
                    }
                    if downloading, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(ink.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(ink.opacity(0.9))
                .padding(.horizontal, 10)
                .padding(.vertical, downloading ? 6 : 0)
                .frame(maxWidth: .infinity, minHeight: 28)
                .overlay(alignment: .bottomLeading) { progress }
                .chromeGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .tooltip(many ? "" : detail, accessibility: false)
            .accessibilityLabel(many ? "\(downloads.shelf.count) downloads" : label(for: item))
            .accessibilityValue(status(for: item, many: many))
            .accessibilityActions {
                if !many || clears {
                    Button(cancels ? "Cancel" : "Dismiss") { dismiss(item, many: many) }
                }
            }
            .holdsSidebar(while: isShowingList)
            .popover(isPresented: $isShowingList, arrowEdge: .top) {
                DownloadShelfPopover(isPresented: $isShowingList)
                    .environment(tabManager)
                    .environment(tabManager.tooltipState)
            }
            .onChange(of: downloads.shelf.isEmpty) { _, empty in
                if empty { isShowingList = false }
            }
            .onDisappear { isShowingList = false }
            .background(isLanding || tabManager.kind == .incognito ? DownloadLanding() : nil)
            .dragging(many || item.state != .finished ? nil : item.destination)
            .onHover { isHovering = $0 }
            .transition(Motion.grow(from: 0.95))
        }
    }

    /// draw-only, so progress never re-lays out the footer
    private var progress: some View {
        Capsule()
            .fill(ink.opacity(0.35))
            .frame(height: 2)
            .scaleEffect(x: downloads.fraction, anchor: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
            .opacity(downloads.shelf.contains { $0.state == .downloading } ? 1 : 0)
            .animation(Motion.fade, value: downloads.fraction)
    }

    @ViewBuilder
    private func symbol(for item: DownloadItem) -> some View {
        switch item.state {
        case .finished: Image(systemName: "checkmark.circle.fill")
        case .failed: Image(systemName: "exclamationmark.circle")
        default:
            if item.isPrivate {
                Image(systemName: "arrow.down.circle")
            } else {
                Image(nsImage: DownloadItem.fileIcon(for: item.filename)).resizable().frame(width: 16, height: 16)
            }
        }
    }

    private func label(for item: DownloadItem) -> String {
        let name = item.isPrivate ? "Private download" : item.filename
        if item.isBlocked { return "Blocked by site · \(name)" }
        return item.state == .failed ? "Failed · \(name)" : name
    }

    private func status(for item: DownloadItem, many: Bool) -> String {
        if many || item.state == .downloading { return downloads.progressText }
        return item.state == .finished ? "Open" : ""
    }

    private func act(on item: DownloadItem, many: Bool) {
        if many {
            isShowingList.toggle()
        } else if isShowingList {
            isShowingList = false
        } else if item.state == .finished {
            if NSEvent.modifierFlags.contains(.command) { item.revealInFinder() } else { item.open() }
            downloads.dismiss(item)
        } else {
            tabManager.openLibrary(.downloads)
        }
    }

    private func dismiss(_ item: DownloadItem, many: Bool) {
        if many {
            for stopped in downloads.shelf where stopped.state != .downloading { downloads.dismiss(stopped) }
        } else if item.state == .downloading {
            item.cancel()
        } else {
            downloads.dismiss(item)
        }
    }
}

private struct DownloadShelfPopover: View {
    @Environment(TabManager.self) private var tabManager
    @Binding var isPresented: Bool
    private var downloads: DownloadManager { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Downloads")
                    .font(.body.weight(.semibold))
                Spacer()
                if downloads.shelf.contains(where: { $0.state != .downloading }) {
                    Button("Clear") { downloads.clearFinished() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                }
                Button("Show All") {
                    isPresented = false
                    tabManager.openLibrary(.downloads)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            if downloads.shelf.count > 5 {
                ScrollView { rows }
                    .frame(height: 310)
            } else {
                rows
            }
        }
        .frame(width: 340)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(downloads.shelf) { item in
                DownloadShelfRow(item: item)
            }
        }
        .padding(6)
    }
}

private struct DownloadShelfRow: View {
    let item: DownloadItem
    @State private var isHovering = false
    private var downloads: DownloadManager { .shared }

    private var title: String {
        let name = item.isPrivate ? "Private download" : item.filename
        if item.isBlocked { return "Blocked by site · \(name)" }
        return item.state == .failed ? "Failed · \(name)" : name
    }

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if item.state == .downloading {
                        Text(item.progressText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if item.state == .finished {
                        Text("Open")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                let detail = item.detailText
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if item.state == .downloading {
                    if item.totalBytes != nil {
                        ProgressView(value: min(max(item.fractionCompleted, 0), 1))
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }
            }

            if item.state == .downloading {
                Button { item.cancel() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .tooltip("Cancel", accessibility: false)
                .accessibilityLabel("Cancel \(title)")
            } else {
                HStack(spacing: 2) {
                    if item.state == .finished, item.destination != nil {
                        Button { item.revealInFinder() } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .tooltip("Show in Finder", accessibility: false)
                        .accessibilityLabel("Show \(title) in Finder")
                    }
                    Button { downloads.dismiss(item) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .tooltip("Dismiss", accessibility: false)
                    .accessibilityLabel("Dismiss \(title)")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(.primary.opacity(isHovering && item.state == .finished ? 0.08 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .onTapGesture {
            guard item.state == .finished else { return }
            if NSEvent.modifierFlags.contains(.command) { item.revealInFinder() } else { item.open() }
            downloads.dismiss(item)
        }
        .onHover { isHovering = $0 }
        .dragging(item.state == .finished ? item.destination : nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityActions {
            if item.state == .downloading {
                Button("Cancel") { item.cancel() }
            } else {
                if item.state == .finished {
                    Button("Open") {
                        item.open()
                        downloads.dismiss(item)
                    }
                    if item.destination != nil {
                        Button("Show in Finder") { item.revealInFinder() }
                    }
                }
                Button("Dismiss") { downloads.dismiss(item) }
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch item.state {
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        default:
            if item.isPrivate {
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(.secondary)
            } else {
                Image(nsImage: DownloadItem.fileIcon(for: item.filename))
                    .resizable()
                    .scaledToFit()
            }
        }
    }
}

/// progress drawn around the Library button while anything is downloading
struct DownloadRing: View {
    @Environment(\.chromeInk) private var ink
    private var downloads: DownloadManager { .shared }

    var body: some View {
        let running = downloads.shelf.contains { $0.state == .downloading }
        Circle()
            .trim(from: 0, to: running ? max(0.04, downloads.fraction) : 1)
            .stroke(ink.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(1)
            .opacity(running ? 1 : 0)
            .animation(Motion.fade, value: downloads.fraction)
            .animation(Motion.fade, value: running)
            .allowsHitTesting(false)
    }
}

private extension View {
    /// a drag carrying `file` out; without one no drag starts at all
    @ViewBuilder func dragging(_ file: URL?) -> some View {
        if let file { onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() } } else { self }
    }
}
