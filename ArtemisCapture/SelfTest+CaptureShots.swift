// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import CoreImage
import SwiftUI
import WebKit

extension Capture {
    func stageShots(of page: WKWebView, in rect: CGRect, folder tokens: URL, lab: CaptureLab, shot: @escaping @MainActor (String, Bool, CGRect) async -> Void) async {
        SelfTest.lab = lab
        await SelfTest.stageShots(of: page, in: rect, tokens: tokens, shot: shot)
    }

    var pasteboard: NSPasteboard {
        get { CaptureLibrary.pasteboard }
        set { CaptureLibrary.pasteboard = newValue }
    }

    var editor: (window: NSWindow, canvas: NSView, marks: Int)? { CaptureEditor.open.last.map { ($0.window, $0.canvas, $0.document.marks.count) } }
}

extension SelfTest {
    static func stageShots(of page: WKWebView, in rect: CGRect, tokens: URL, shot: @MainActor (String, Bool, CGRect) async -> Void) async {
        let (clipboard, styles) = (CaptureLibrary.pasteboard, UserDefaults.standard.data(forKey: CaptureEditor.stylesKey))
        CaptureLibrary.pasteboard = NSPasteboard(name: NSPasteboard.Name("artemis-addonshots-\(UUID().uuidString)"))
        // the site's pictures fade in after a load
        try? await Task.sleep(for: .seconds(3))
        if let editor = await PageCaptureFlow.take(.visible, of: CapturePage(webView: page)) {
            let document = editor.document, w = document.size.width, h = document.size.height
            editor.window.setFrame(rect.insetBy(dx: 30, dy: 10), display: true)
            editor.tool = .select
            document.add([
                CaptureMark(kind: .box, from: CGPoint(x: w * 0.05, y: h * 0.2), to: CGPoint(x: w * 0.45, y: h * 0.34), color: .red),
                CaptureMark(kind: .arrow, from: CGPoint(x: w * 0.62, y: h * 0.5), to: CGPoint(x: w * 0.47, y: h * 0.3), color: .red),
                CaptureMark(kind: .counter, from: CGPoint(x: w * 0.06, y: h * 0.5), to: CGPoint(x: w * 0.06, y: h * 0.5), color: .blue),
                CaptureMark(kind: .counter, from: CGPoint(x: w * 0.06, y: h * 0.6), to: CGPoint(x: w * 0.06, y: h * 0.6), color: .blue),
                CaptureMark(kind: .highlight, from: CGPoint(x: w * 0.09, y: h * 0.47), to: CGPoint(x: w * 0.4, y: h * 0.53), color: .yellow.faded(0.45)),
                CaptureMark(kind: .pixelate, from: CGPoint(x: w * 0.6, y: h * 0.06), to: CGPoint(x: w * 0.95, y: h * 0.13), color: .red),
                CaptureMark(kind: .measure, from: CGPoint(x: w * 0.55, y: h * 0.9), to: CGPoint(x: w * 0.95, y: h * 0.9), color: .green),
            ])
            editor.selection = CGRect(x: w * 0.55, y: h * 0.55, width: w * 0.35, height: h * 0.25).integral
            await settle { editor.selectionAnchor != nil }
            await shot("pane-capture-select", editor.selectionAnchor != nil, editor.window.frame)
            editor.apply(.spotlight)
            editor.tool = .arrow
            await shot("pane-capture-spotlight", document.marks.last?.kind == .spotlight, editor.window.frame)
            for (tool, name) in [(CaptureTool.arrow, "pane-capture-arrow-options"), (.shape, "pane-capture-shape-options"), (.spotlight, "pane-capture-spotlight-options"), (.measure, "pane-capture-measure-options")] {
                let panel = tool == .shape ? CaptureEditor.Panel.color : .options
                func showsPopover() -> Bool { NSApp.windows.contains { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") } }
                // a popover closing as its button leaves clears a panel of the same name
                editor.panel = nil
                await settle { !showsPopover() }
                (editor.tool, editor.panel) = (tool, panel)
                if tool == .shape { editor.style.fill = .yellow }
                await settle { showsPopover() }
                try? await Task.sleep(for: .milliseconds(400))
                await shot(name, editor.panel == panel, editor.window.frame)
            }
            (editor.tool, editor.panel) = (.select, nil)
            let canvas = editor.canvas
            func ruling(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: editor.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
            }
            let over = CGPoint(x: (w * 0.3 + document.origin.x) / document.scale, y: (h * 0.27 + document.origin.y) / document.scale)
            if let moved = NSEvent.mouseEvent(
                with: .mouseMoved, location: canvas.convert(over, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            {
                canvas.mouseMoved(with: moved)
            }
            ruling(.keyDown, 18).map(canvas.keyDown)
            ruling(.keyDown, 123, .shift).map(canvas.keyDown)
            await shot("pane-capture-ruler", canvas.ruler?.end == false, editor.window.frame)
            ruling(.keyUp, 18).map(canvas.keyUp)
            (editor.tool, editor.panel) = (.arrow, nil)
            await shot("capture", true, editor.window.frame)
            await editor.redact()
            // a popover is its own window: imaged alone, whatever else is on screen stays out of it
            typealias CreateImage = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
            let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
            for (panel, title) in [(CaptureEditor.Panel.look, "look"), (.export, "export"), (.presets, "presets"), (.scan, "scan")] {
                let before = Set(NSApp.windows.map(\.windowNumber))
                editor.panel = panel
                await settle(.seconds(5)) { NSApp.windows.contains { !before.contains($0.windowNumber) && $0.isVisible } }
                try? await Task.sleep(for: .seconds(1))
                let popover = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }
                let image = popover.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                record("addon shots: pane-capture-\(title) is imaged", (try? png?.write(to: tokens.appending(path: "pane-capture-\(title).png"))) != nil)
                editor.panel = nil
                await settle(.seconds(5)) { popover?.isVisible != true }
            }
            let note = CGContext(
                data: nil, width: 1200, height: 760, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            note?.setFillColor(CGColor(gray: 1, alpha: 1))
            note?.fill(CGRect(x: 0, y: 0, width: 1200, height: 760))
            let noted = [
                "Delivery note 41", "Signed off by Grace Hopper", "Mail ada@example.com or call +44 20 7946 0958",
                "Card 4242 4242 4242 4242", "Download q3-report.pdf from files.example.org",
            ]
            for (index, text) in noted.enumerated() {
                note?.textPosition = CGPoint(x: 60, y: 660 - index * 84)
                let font = NSFont.systemFont(ofSize: 34, weight: index == 0 ? .bold : .regular)
                note.map { CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])), $0) }
            }
            if let code = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("https://files.example.org/order/41".utf8)])?.outputImage
                .flatMap({ CIContext().createCGImage($0, from: $0.extent) })
            {
                note?.interpolationQuality = .none
                note?.draw(code, in: CGRect(x: 60, y: 50, width: 220, height: 220))
            }
            if let image = note?.makeImage() {
                let file = FileManager.default.temporaryDirectory.appending(path: "artemis-addonshots-\(UUID().uuidString).png")
                let found = CaptureEditor(image: image, scale: 2, file: file, source: nil, isTemporary: true, copied: false)
                found.window.setFrame(rect.insetBy(dx: 30, dy: 10), display: true)
                found.showScan()
                await settle(.seconds(20)) { found.scan != nil && found.exposed.isEmpty }
                await settle { NSApp.windows.contains { $0 != found.window && $0 != editor.window && $0.isVisible && $0.className.contains("Popover") } }
                try? await Task.sleep(for: .seconds(1))
                await shot("pane-capture-scan-found", found.hits.contains { $0.kind == .name }, found.window.frame)
                found.window.close()
                try? FileManager.default.removeItem(at: file)
            }
            for (layout, compact) in [("preview", false), ("compact", true)] {
                UserDefaults.standard.set(compact, forKey: CaptureKeys.exportCompact)
                editor.export = CaptureExport(format: .jpeg, quality: 0.8, maxBytes: 150_000)
                editor.panel = .export
                await settle { labelled("Export Size") != nil }
                try? await Task.sleep(for: .seconds(2))
                let panel = NSApp.windows.first { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") }
                let png = panel.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                    .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                record("addon shots: pane-capture-export-\(layout) is imaged", (try? png?.write(to: tokens.appending(path: "pane-capture-export-\(layout).png"))) != nil)
                editor.panel = nil
                await settle(.seconds(5)) { panel?.isVisible != true }
            }
            UserDefaults.standard.removeObject(forKey: CaptureKeys.exportCompact)
            editor.export = CaptureExport()
            editor.panel = .presets
            let edits = await tapLabelled("Edit \(CapturePreset.all[0].name)")
            await settle { labelled("Preset Name") != nil }
            try? await Task.sleep(for: .seconds(1))
            let form = NSApp.windows.first { $0 != editor.window && $0.isVisible && $0.className.contains("Popover") }
            let formPNG = form.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            record("addon shots: pane-capture-preset-edit is imaged", edits && (try? formPNG?.write(to: tokens.appending(path: "pane-capture-preset-edit.png"))) != nil)
            editor.panel = nil
            let file = editor.file
            editor.window.close()
            try? await Task.sleep(for: .seconds(1))
            try? FileManager.default.removeItem(at: file)
        }
        CaptureLibrary.pasteboard.releaseGlobally()
        CaptureLibrary.pasteboard = clipboard
        UserDefaults.standard.set(styles, forKey: CaptureEditor.stylesKey)
    }
}
#endif
