// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// Tidy Tabs at work, then what it did, with an Undo while that tidy is still the last act
struct TidyPill: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink

    var body: some View {
        if tabManager.isTidying {
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini)
                Text("Tidying tabs…")
            }
            .modifier(Pill(ink: ink))
        } else if let note = tabManager.tidyNote {
            HStack(spacing: 8) {
                Text(note.text).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if note.act != nil {
                    Button("Undo") {
                        if isLast(note) {
                            tabManager.undo.undo()
                            UndoRoute.shared.refresh()
                        }
                        tabManager.tidyNote = nil
                    }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .accessibilityLabel("Undo Tidy Tabs")
                }
            }
            .modifier(Pill(ink: ink))
            .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange, object: tabManager.undo)) { _ in
                tabManager.tidyNote = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup, object: tabManager.undo)) { _ in
                if !isLast(note) { tabManager.tidyNote = nil }
            }
        }
    }

    private func isLast(_ note: TidyNote) -> Bool {
        note.act != nil && tabManager.undo.canUndo && (tabManager.undo as? BrowserUndo)?.undoSerial == note.act
    }

    private struct Pill: ViewModifier {
        let ink: Color

        func body(content: Content) -> some View {
            content
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 28)
                .chromeGlass(in: .capsule)
                .transition(Motion.grow(from: 0.95))
        }
    }
}
