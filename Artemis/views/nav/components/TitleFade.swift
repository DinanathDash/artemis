// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

extension View {
    /// one line of `text`: where it doesn't fit it is clipped at the end it runs off, under a soft fade, never
    /// an ellipsis. the fade rides the line's edge, so it moves in with a control that takes the room
    func fadesWhenTooLong(_ text: String) -> some View {
        modifier(TitleFade(rightToLeft: text.startsRightToLeft))
    }
}

private struct TitleFade: ViewModifier {
    let rightToLeft: Bool
    @Environment(\.layoutDirection) private var direction
    /// the line's own width and the room it has, nil until first laid out
    @State private var natural: CGFloat?
    @State private var room: CGFloat?

    static let fade: CGFloat = 20

    func body(content: Content) -> some View {
        let overflows = (natural ?? 0) > (room ?? .infinity) + 0.5
        // a title written against the layout's direction ends on the leading side
        let endsLeading = rightToLeft != (direction == .rightToLeft)
        Overhang(fromTrailing: overflows && endsLeading) {
            content.onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                ease(natural == nil) { natural = width }
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            ease(room == nil) { room = width }
        }
        .mask {
            HStack(spacing: 0) {
                if endsLeading { edge(fading: overflows, toward: .leading) }
                Rectangle()
                if !endsLeading { edge(fading: overflows, toward: .trailing) }
            }
            // clips only across: accents and descenders reach past the line
            .padding(.vertical, -10)
        }
    }

    /// a first measure lands as is, so a title arrives already faded; later ones ease with the row
    private func ease(_ first: Bool, _ change: () -> Void) {
        if first { change() } else { withAnimation(Motion.hover, change) }
    }

    private func edge(fading: Bool, toward end: HorizontalEdge) -> some View {
        LinearGradient(colors: end == .trailing ? [.black, .clear] : [.clear, .black], startPoint: .leading, endPoint: .trailing)
            .flipsForRightToLeftLayoutDirection(true)
            .frame(width: fading ? Self.fade : 0)
    }
}

/// its one subview at its ideal width, in no more room than offered, held from the leading or trailing edge
private struct Overhang: Layout {
    let fromTrailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: min(ideal.width, proposal.width ?? ideal.width), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let line = subviews.first else { return }
        line.place(
            at: CGPoint(x: fromTrailing ? bounds.maxX : bounds.minX, y: bounds.midY),
            anchor: fromTrailing ? .trailing : .leading, proposal: ProposedViewSize(line.sizeThatFits(.unspecified)))
    }
}

extension String {
    /// whether the first letter is from a right-to-left script, which sets a line's direction
    var startsRightToLeft: Bool {
        guard let first = unicodeScalars.first(where: { $0.properties.isAlphabetic }) else { return false }
        switch first.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
        default: return false
        }
    }
}
