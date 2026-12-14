// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

extension NSFont {
    /// `font` as text attributes. AppKit can return no object from a lookup declared non-optional, and
    /// CoreText throws on a font attribute with no value, so such a font gives none
    static func attribute(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        unsafeBitCast(font, to: UnsafeRawPointer?.self) == nil ? [:] : [.font: font]
    }
}
