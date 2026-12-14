// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the sidebar footer's word that coding agents are connected, up for as long as one is; a click shows them in Settings
struct AgentPill: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        if let title = AgentBridge.shared.connectedTitle {
            Button { SettingsSpotlight.shared.reveal(.connectedAgents) } label: {
                HStack(spacing: 7) {
                    AgentMarkFace().frame(width: 14, height: 14)
                    Text(title).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 28)
                .chromeGlass(in: .capsule, interactive: true)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .tooltip("It can read and control tabs in the spaces shared with agents. Click to see or disconnect it.")
            .transition(Motion.grow(from: 0.95))
        }
    }
}
