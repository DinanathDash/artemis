// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// Watch for Changes…: a sheet over the window, or a hint over the page while the picker runs in it
struct PageWatchOverlay: View {
    @Environment(TabManager.self) private var tabManager

    var body: some View {
        if let draft = tabManager.watchDraft {
            if draft.isPicking {
                Text("Click the part to watch. Esc keeps the last choice.")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 14)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else {
                ZStack {
                    Color.black.opacity(0.25)
                        .contentShape(Rectangle())
                        .onTapGesture { tabManager.endWatchDraft() }
                    PageWatchSheet(draft: draft)
                        .offset(y: -20)
                }
            }
        }
    }
}

private struct PageWatchSheet: View {
    @Environment(TabManager.self) private var tabManager
    @Bindable var draft: PageWatchDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Watch for Changes")
                    .font(.title3.weight(.semibold))
                Text(draft.tab.displayTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Image(systemName: draft.pick == nil ? "doc.text" : "viewfinder")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(draft.pick?.name ?? "The whole page")
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let pick = draft.pick {
                    Button("Whole Page") {
                        BoostZap.peek(pick.selector, on: false, in: draft.tab)
                        draft.pick = nil
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                }
                Button(draft.pick == nil ? "Pick a Part…" : "Pick Again…") { tabManager.pickWatchedPart() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(10)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: Radius.field, style: .continuous))

            Picker("Check", selection: $draft.every) {
                ForEach(PageWatch.Every.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()

            HStack {
                Button("Cancel") { tabManager.endWatchDraft() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Watch") { tabManager.saveWatch() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 400)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .animation(Motion.pop, value: draft.pick)
    }
}

/// a profile's watched pages: how often each is read, pausing, and removing
struct PageWatchSection: View {
    let store: PageWatchStore

    var body: some View {
        if !store.watches.isEmpty {
            SettingsCard(
                title: "Watched Pages",
                info: "Choose Watch for Changes… in the View menu. Pages are read in the background on this Mac, signed in as this profile."
            ) {
                ForEach(store.watches) { watch in
                    row(watch)
                        .settingsAnchor(watch.id == store.watches.first?.id ? .pageWatches : nil)
                }
            }
        }
    }

    private func row(_ watch: PageWatch) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(watch.title.isEmpty ? watch.url.host() ?? "" : watch.title)
                    .lineLimit(1)
                Text(detail(watch))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Menu {
                Picker("Check", selection: every(watch)) {
                    ForEach(PageWatch.Every.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Button(watch.paused ? "Resume" : "Pause") {
                    store.update(watch.id) { $0.paused.toggle() }
                    PageWatcher.shared.reschedule()
                }
                Divider()
                Button("Remove", role: .destructive) { store.remove(watch.id) }
            } label: {
                HStack(spacing: 6) {
                    Text(watch.paused ? "Paused" : watch.every.title)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(.primary.opacity(0.1), in: .circle)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options for \(watch.title)")
        }
    }

    private func detail(_ watch: PageWatch) -> String {
        let what = watch.selector == nil ? "Whole page" : watch.text.map { LiveRow.plain(String($0.prefix(40))) } ?? watch.part ?? ""
        if watch.failed { return "\(what) · Couldn’t read it last time" }
        guard let checked = watch.checked else { return what }
        return "\(what) · Checked \(checked.formatted(.relative(presentation: .named)))"
    }

    private func every(_ watch: PageWatch) -> Binding<PageWatch.Every> {
        Binding(get: { watch.every }, set: { value in store.update(watch.id) { $0.every = value } })
    }
}
