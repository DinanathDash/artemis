// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// an installed add-on's own page: its demo, its settings, then Remove
struct AddonPage: View {
    let id: Addons.ID

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 14) {
                AddonDemo(id: id, radius: Radius.card).frame(maxWidth: 520).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 2) {
                    Text(id.title).font(.title.bold())
                    Text(id.detail).font(.body).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
            }
            switch id {
            case .boosts: BoostsSection()
            case .devTools:
                SettingsCard {
                    SettingsPlainRow(title: "Developer Mode on local sites") {
                        Button("General…") { SettingsSpotlight.shared.reveal(.developerBar) }
                    }
                }
            case .webApps: WebAppsCard()
            case .intelligence: IntelligenceSections()
            case .agent:
                BuiltInAgentCard()
                AgentSections()
            case .capture: CaptureCard()
            case .easels: EmptyView()
            }
            SettingsCard {
                SettingsPlainRow(title: "Remove \(id.title)", info: "Turns it off and deletes its download. What you made with it is kept.") {
                    AddonButton(id: id)
                }
            }
        }
    }
}

private struct CaptureCard: View {
    @AppStorage(CaptureLibrary.showsScreenshotsKey) private var capturesShowScreenshots = true
    @AppStorage(CaptureKeys.standingPreset) private var capturePreset = ""
    @AppStorage(CaptureKeys.presets) private var capturePresets: Data?
    @AppStorage(CaptureKeys.warns) private var capturesWarn = true
    @AppStorage(CaptureKeys.asksToDelete) private var capturesAskToDelete = true
    @AppStorage(CaptureKeys.rulerZooms) private var captureRulerZooms = true
    @AppStorage(CaptureKeys.exportCompact) private var captureExportCompact = false

    var body: some View {
        let plugin = Addons.capture
        SettingsCard(title: "Captures") {
            SettingsToggle(
                title: "Show macOS screenshots in Library",
                isOn: $capturesShowScreenshots.undoable("Screenshots in Library"))
            .settingsAnchor(.capturesScreenshots)
            SettingsPopUp(
                title: "Apply to every capture",
                info: "A preset dresses, redacts and sizes a capture as it is taken. Make your own in the capture editor.",
                selection: $capturePreset,
                options: [(value: "", label: "Nothing")] + (plugin?.presets(in: capturePresets) ?? []).map { (value: $0.id, label: $0.name) })
            .settingsAnchor(.capturesPreset)
            plugin?.presetRows()
            SettingsPlainRow(title: "Export panel") {
                GlassSegments(
                    title: "Export panel", selection: $captureExportCompact.undoable("Export Panel"),
                    options: [(false, "Large"), (true, "Compact")])
            }
            .settingsAnchor(.capturesExport)
            SettingsToggle(
                title: "Warn about sensitive text",
                info: "Before a capture is copied, saved or shared with an email address, card number, password or key still readable. Captures are read on this Mac.",
                isOn: $capturesWarn.undoable("Sensitive Text Warning"))
            .settingsAnchor(.capturesWarn)
            SettingsToggle(
                title: "Ask before deleting a capture",
                info: "Closing the capture editor deletes the capture and its changes. Export, copy or drag it out first to keep it.",
                isOn: $capturesAskToDelete.undoable("Ask Before Deleting"))
            .settingsAnchor(.capturesAskToDelete)
            SettingsToggle(
                title: "Magnify a ruler's edge",
                info: "Hold 1 or 2 for a ruler, then ⇧ and an arrow to pick an end. A lens shows that end's pixels enlarged while you move it.",
                isOn: $captureRulerZooms.undoable("Ruler Lens"))
            .settingsAnchor(.capturesRulerZoom)
            if Addons.shared.installed.contains(.intelligence) {
                SettingsPlainRow(title: "Spot secrets in captures") {
                    Button("Intelligence…") { SettingsSpotlight.shared.reveal(.captureSecrets) }
                }
            }
        }
    }
}

/// the sites installed as apps
private struct WebAppsCard: View {
    @State private var removingApp: UUID?
    @State private var webApps = WebApps.shared
    @Environment(TabManager.self) private var tabManager

    var body: some View {
        SettingsCard(
            title: "Apps",
            info: "File › Install as App… gives the site you're on a window of its own. An app signs in as the space it was installed from, and opens links to other sites here. Drag its launcher from Applications › Artemis Apps to the Dock to keep it there."
        ) {
            if webApps.apps.isEmpty {
                Text("No apps yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsAnchor(.webApps)
            }
            ForEach(webApps.apps) { app in
                appRow(app).settingsAnchor(app.id == webApps.apps.first?.id ? .webApps : nil)
            }
        }
    }

    private func appRow(_ app: WebApp) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = FaviconStore.shared.icon(for: app.url.host()) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "globe")
                }
            }
            .frame(width: 16, height: 16)
            Text(app.name).lineLimit(1)
            Text(app.url.host() ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let space = app.space(in: tabManager.spaces) {
                SpaceGlyph(icon: space.icon, size: 12)
                    .foregroundStyle(space.appearance.accent)
                Text(space.name)
                    .foregroundStyle(.secondary)
            } else {
                Label("Profile deleted", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
                    .labelStyle(.titleAndIcon)
            }
            Button("Open") { webApps.open(app) }
                .disabled(app.space(in: tabManager.spaces) == nil)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([webApps.launcher(of: app)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .tooltip("Show launcher in Finder")
            .accessibilityLabel("Show \(app.name)’s launcher in Finder")
            Button {
                removingApp = app.id
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .tooltip("Remove app")
            .accessibilityLabel("Remove \(app.name)")
            .confirmationDialog(
                "Remove \(app.name) and its launcher?", isPresented: Binding { removingApp == app.id } set: { if !$0 { removingApp = nil } }
            ) {
                Button("Remove", role: .destructive) { webApps.remove(app) }
            }
        }
    }
}
