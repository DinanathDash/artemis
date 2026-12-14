// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreGraphics

/// the app's corner radii, in points. a shape nested in another by `padding` is concentric
/// with it: `inner(outer, padding)`
public enum Radius {
    /// favicons, thumbnails, keycaps
    public static let glyph: CGFloat = 4
    /// inline buttons and chips
    public static let control: CGFloat = 6
    /// text fields, buttons, grid cells, swatches
    public static let field: CGFloat = 8
    /// sidebar and list rows, tiles
    public static let row: CGFloat = 10
    /// cards, sheets, popover-sized glass
    public static let card: CGFloat = 14
    /// floating glass panels: the command bar, the tab switcher, Quick Launch
    public static let panel: CGFloat = 22
    /// the onboarding and What's New stage cards
    public static let stage: CGFloat = 32

    public static func inner(_ outer: CGFloat, padding: CGFloat) -> CGFloat { max(outer - padding, 0) }
}
