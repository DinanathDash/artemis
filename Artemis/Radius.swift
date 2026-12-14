// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

@_exported import ArtemisKit
import CoreGraphics

extension Radius {
    /// what macOS clips a window to; Peek and the sidebar overlay share it
    static let window = CGFloat(WindowChrome.outerWindowRadius)
}
