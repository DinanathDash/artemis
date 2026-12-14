// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI

/// the Library's easels: the current profile's, newest edit first
struct EaselsList: View {
    @Environment(TabManager.self) private var tabManager
    let query: String
    /// nil until the folder has been read
    @State private var easels: [EaselInfo]?
    @State private var doomed: EaselInfo?

    private var folder: URL { EaselPages.folder(of: tabManager.currentProfile) }

    var body: some View {
        let locked = EaselPages.locked()
        let visible = (easels ?? []).filter { !locked.contains($0.id) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
        Group {
            if easels?.isEmpty == true {
                LibraryEmptyState(title: "No easels yet", detail: "Choose New Easel from the sidebar's menu" + (Addons.shared.arcEaselImport ? ", or drop the ZIP of Arc's easels here." : "."))
            } else if easels != nil, visible.isEmpty {
                LibraryEmptyState(title: "No easels match", detail: "Try a different search.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visible) { easel in
                            EaselRow(easel: easel) { doomed = easel }
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
        }
        .confirmationDialog(
            "Delete “\(doomed?.name ?? "")”?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed
        ) { easel in
            Button("Move to Trash", role: .destructive) {
                EaselPages.shared.delete(easel.id, in: folder)
                easels?.removeAll { $0.id == easel.id }
            }
        } message: { _ in
            Text("Its tabs close. The easel can be put back from the Trash.")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard Addons.shared.arcEaselImport, let url = urls.first, url.isFileURL else { return false }
            Task { await tabManager.importArcEasels(url) }
            return true
        }
        .task(id: folder) { easels = Addons.easels?.easels(in: folder) ?? [] }
        .onReceive(NotificationCenter.default.publisher(for: EaselPages.imported)) { _ in easels = Addons.easels?.easels(in: folder) ?? [] }
    }
}

private struct EaselRow: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let easel: EaselInfo
    let trash: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.3.group")
                .foregroundStyle(ink.opacity(0.7))
                .frame(width: 18)
            Text(easel.name)
                .lineLimit(1)
                .foregroundStyle(ink.opacity(0.9))
            Spacer(minLength: 4)
            Text(easel.edited, format: .relative(presentation: .named))
                .font(.subheadline)
                .foregroundStyle(ink.opacity(0.45))
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(RowHighlight(opacity: isHovering ? 0.09 : 0))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .animation(Motion.hover, value: isHovering)
        .onHover { isHovering = $0 }
        .onTapGesture { tabManager.openEasel(easel.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tabManager.openEasel(easel.id) }
        .contextMenu {
            Group {
                Button("Open", systemImage: "arrow.up.right") { tabManager.openEasel(easel.id) }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive, action: trash)
            }
            .labelStyle(.titleAndIcon)
        }
    }
}
