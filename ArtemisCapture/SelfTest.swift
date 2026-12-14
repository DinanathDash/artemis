// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import WebKit

enum SelfTest {
    static var lab: CaptureLab!

    static func record(_ name: String, _ ok: Bool, _ detail: String = "") { lab.record(name, ok, detail) }

    static func note(_ text: String) { lab.note(text) }

    static func load(_ tab: CapturePage, html: String, at base: String = "https://selftest.example/") async {
        await lab.load(tab.webView, html: html, at: base)
    }

    /// the element labelled `label` in a visible window, sheets first, or in `window`
    static func labelled(_ label: String, in window: NSWindow? = nil) -> NSObject? {
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return [e] + children.compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        let windows = window.map { [$0] } ?? NSApp.windows.filter(\.isVisible).sorted { $0.isSheet && !$1.isSheet }
        return windows.compactMap(\.contentView).lazy.flatMap { elements($0) }.first {
            $0.responds(to: Selector(("accessibilityLabel"))) && $0.value(forKey: "accessibilityLabel") as? String == label
        }
    }

    /// presses the control labelled `label`, as VoiceOver would, once it shows
    static func tapLabelled(_ label: String, in window: NSWindow? = nil) async -> Bool {
        await settle(.seconds(10)) { labelled(label, in: window) != nil }
        return labelled(label, in: window)?.perform(Selector(("accessibilityPerformPress"))) != nil
    }

    /// wait for `condition`, up to `timeout`
    static func settle(_ timeout: Duration = .seconds(3), until condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }
}

extension Capture: CaptureSelfTests {
    func selfTest(_ group: String, in lab: CaptureLab) async {
        SelfTest.lab = lab
        switch group {
        case "capture": await SelfTest.testCapture()
        case "captureexport": await SelfTest.testCaptureExport()
        case "captureruler": await SelfTest.testCaptureRuler()
        case "capturespeed": await SelfTest.testCaptureSpeed()
        case "captureedges": await SelfTest.testCaptureEdges()
        case "capturesensitive": await SelfTest.testCaptureSensitive()
        default: lab.record("capture: the add-on has tests named \(group)", false, "")
        }
    }
}
#endif
