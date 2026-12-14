// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import ImageIO
import SwiftUI

extension Easels: EaselSelfTests {
    func selfTest(_ group: String, in lab: CaptureLab) async {
        switch group {
        case "easelcanvas": await EaselTests(lab: lab, service: self).canvas()
        default: lab.record("easels: the add-on has tests named \(group)", false, "")
        }
    }

    func drop(_ board: NSPasteboard, on canvas: NSView, from source: Any?) -> Bool {
        (canvas as? EaselCanvas)?.drop(board, at: .zero, from: source) ?? false
    }

    func holdPen(_ held: Bool, on canvas: NSView) { (canvas as? EaselCanvas)?.tool = held ? .draw(.ink) : .select }

    func playerFrame(ofItem index: Int, on canvas: NSView) -> CGRect? {
        guard let canvas = canvas as? EaselCanvas, canvas.easel.items.indices.contains(index) else { return nil }
        return canvas.videoArea(canvas.easel.items[index])
    }

    func stageDemo(in folder: URL, pictures: [Data]) -> String? {
        guard let made = create(in: folder), let easel = EaselDocument.open(made.id, in: folder) else { return nil }
        let stored = pictures.map { EaselDocument.store($0, in: easel.assets) }
        func picture(_ index: Int) -> (asset: String, size: CGSize)? { stored.indices.contains(index) ? stored[index] : nil }
        var site = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Artemis, a browser for the Mac", at: CGPoint(x: 0, y: 150))
        site.asset = picture(0)?.asset
        var notes = EaselItem.link(
            URL(string: "https://github.com/artemisbrowser/artemis/releases")!, title: "Releases · artemisbrowser/artemis", at: CGPoint(x: 0, y: 236))
        notes.asset = picture(1)?.asset
        var items: [EaselItem] = [
            .text("Welcome home.", size: .title, at: .zero, width: 300),
            .text("A free sidebar browser for the Mac, with spaces, Peek and split view, and ads blocked from the first page.", at: CGPoint(x: 0, y: 58), width: 290),
            site, notes,
            .text("Moving from Arc", size: .heading, at: CGPoint(x: 0, y: 340)),
            .text("· Bring the Arc sidebar over\n· Export the easels from Arc\n· Try Peek and split view", at: CGPoint(x: 0, y: 374)),
        ]
        if let top = picture(0) { items.append(.image(asset: top.asset, size: top.size, at: CGPoint(x: 340, y: 0))) }
        if let release = picture(1) { items.append(.image(asset: release.asset, size: release.size, at: CGPoint(x: 340, y: 320))) }
        let swoop = (0...24).map { step -> CGPoint in
            let t = CGFloat(step) / 24
            return CGPoint(x: 210 * t, y: 46 + 4 * sin(t * 14))
        }
        items += [
            EaselItem.drawn(.oval, through: [CGPoint(x: -12, y: 330), CGPoint(x: 186, y: 368)], color: .orange, weight: 2),
            EaselItem.drawn(.arrow, through: [CGPoint(x: 250, y: 430), CGPoint(x: 330, y: 400)], color: .blue, weight: 4),
            EaselItem.drawn(.ink, through: swoop, color: .red, weight: 2),
        ].compactMap { $0 }
        easel.change { $0 = items }
        easel.rename("Artemis website")
        easel.save()
        return made.id
    }
}

/// the real host, the tooltips it draws noted with their keycaps
private final class NotedHost: AddonHost, AddonDesign {
    let real: AddonHost
    var tips: [(text: String, keys: [String])] = []

    init(_ real: AddonHost) { self.real = real }

    func add(_ command: PageCommand) { real.add(command) }
    var design: AddonDesign { self }
    var capture: CaptureHost { real.capture }
    var intelligence: IntelligenceHost { real.intelligence }
    var easels: EaselHost { real.easels }

    func tooltip(_ view: AnyView, _ text: String) -> AnyView { tooltip(view, text, keys: []) }
    func tooltip(_ view: AnyView, _ text: String, keys: [String]) -> AnyView {
        tips.append((text, keys))
        return real.design.tooltip(view, text, keys: keys)
    }
    func segments(_ title: String, selection: Binding<Int>, labels: [String], width: CGFloat?) -> AnyView {
        real.design.segments(title, selection: selection, labels: labels, width: width)
    }
    func infoButton(_ text: String) -> AnyView { real.design.infoButton(text) }
    func colorSwatch(_ color: Binding<Color>) -> AnyView { real.design.colorSwatch(color) }
    func trafficLights() -> AnyView { real.design.trafficLights() }
    var trafficLightsSize: CGSize { real.design.trafficLightsSize }
    func dragStrip() -> AnyView { real.design.dragStrip() }
    func settingsRow(_ title: String, info: String, setting: String, control: AnyView) -> AnyView {
        real.design.settingsRow(title, info: info, setting: setting, control: control)
    }
}

struct EaselTests {
    let lab: CaptureLab
    let service: Easels
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("easel-selftest-\(UUID().uuidString)", isDirectory: true)

    private func record(_ name: String, _ ok: Bool, _ detail: String = "") { lab.record("easelcanvas: " + name, ok, detail) }

    /// a canvas on a new easel, in a window that is never shown
    private func stage() -> (EaselCanvas, NSWindow)? {
        guard let made = service.create(in: folder), let canvas = service.canvas(made.id, in: folder) as? EaselCanvas else { return nil }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(canvas)
        canvas.pasteboard = NSPasteboard.withUniqueName()
        return (canvas, window)
    }

    /// `at` in canvas points
    private func mouseEvent(_ type: NSEvent.EventType, _ at: CGPoint, on canvas: EaselCanvas, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: canvas.convert(canvas.toView(at), to: nil), modifierFlags: flags, timestamp: 0,
            windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private func mouse(_ type: NSEvent.EventType, _ at: CGPoint, on canvas: EaselCanvas, flags: NSEvent.ModifierFlags = []) {
        guard let event = mouseEvent(type, at, on: canvas, flags: flags) else { return }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    private func drag(_ canvas: EaselCanvas, from: CGPoint, by steps: [CGSize], flags: NSEvent.ModifierFlags = []) {
        mouse(.leftMouseDown, from, on: canvas)
        var at = from
        for step in steps {
            at = CGPoint(x: at.x + step.width, y: at.y + step.height)
            mouse(.leftMouseDragged, at, on: canvas, flags: flags)
        }
        mouse(.leftMouseUp, at, on: canvas)
    }

    private func menu(at: CGPoint, on canvas: EaselCanvas) -> NSMenu? { mouseEvent(.rightMouseDown, at, on: canvas).flatMap { canvas.menu(for: $0) } }

    @discardableResult private func choose(_ title: String, in menu: NSMenu?) -> Bool {
        guard let menu, let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// pictures are stored off the main thread; waits up to 5 s for `easel` to hold `count` items
    private func settle(_ easel: EaselDocument, count: Int) async {
        for _ in 0..<100 where easel.items.count < count { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// pictures are decoded off the main thread; waits up to 5 s for `canvas` to hold `asset` at least `side` pixels long
    private func decoded(_ asset: String, side: CGFloat, on canvas: EaselCanvas) async -> NSImage? {
        for _ in 0..<100 {
            if let image = canvas.picture(asset, side: side), max(image.size.width, image.size.height) >= side { return image }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return canvas.picture(asset, side: side)
    }

    private func png(_ side: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side / 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    func canvas() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let realHost: AddonHost = Easels.host
        let noted = NotedHost(realHost)
        Easels.host = noted
        let chrome = EaselChrome()
        for bar in [AnyView(EaselTools(model: chrome)), AnyView(EaselZoom(model: chrome)), AnyView(EaselShare(model: chrome)), AnyView(EaselInks(model: chrome))] {
            _ = NSHostingView(rootView: bar).fittingSize
        }
        Easels.host = realHost
        record(
            "the bars' tooltips show a shortcut as keycaps, never in brackets",
            !noted.tips.isEmpty && !noted.tips.contains { $0.text.contains("(") }
                && noted.tips.contains { $0.text == "Select" && $0.keys == ["V"] } && noted.tips.contains { $0.text == "Undo" && $0.keys == ["⌘", "Z"] },
            noted.tips.map { "\($0.text) \($0.keys.joined())" }.joined(separator: ", "))

        guard let (canvas, window) = stage() else { return record("a new easel gives a canvas", false) }
        defer { window.close() }
        let easel = canvas.easel
        let json = folder.appendingPathComponent(easel.id).appendingPathComponent("easel.json")

        canvas.tool = .draw(.box)
        drag(canvas, from: CGPoint(x: 60, y: 50), by: [CGSize(width: 40, height: 20), CGSize(width: 30, height: 10)])
        canvas.tool = .select
        let firstAt = easel.items.first.map { canvas.toView($0.frame.origin) }
        let firstView = EaselCanvas(easel)
        firstView.frame = canvas.frame
        let firstAgain = easel.items.first.map { firstView.toView($0.frame.origin) }
        record(
            "a first item stays where it was drawn, and opens there again",
            easel.items.count == 1 && firstAt == CGPoint(x: 60, y: 50) && firstAgain == firstAt && firstView.zoom == 1, "drawn \(String(describing: firstAt)), reopened \(String(describing: firstAgain))")
        easel.change { $0 = [.text("top", at: .zero), .text("foot", at: CGPoint(x: 0, y: 540))] }
        let end = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)
        end.map(canvas.keyDown)
        let pastFoot = canvas.toCanvas(CGPoint(x: 0, y: canvas.bounds.maxY)).y - (canvas.content?.maxY ?? 0)
        let linkedEasel = service.create(in: folder)
        let linkedIn = linkedEasel.map { service.addLink(URL(string: "https://artemisbrowser.app/")!, to: $0.id, in: folder) } ?? false
        let linkedAt = linkedEasel.flatMap { EaselDocument.open($0.id, in: folder)?.items.first?.frame.origin }
        record(
            "content just shorter than the view still scrolls a margin past it, and the app lands a first item clear of the corner",
            abs(pastFoot - EaselCanvas.margin) < 1 && linkedIn && linkedAt == CGPoint(x: 60, y: 60),
            "\(pastFoot) past the foot, link at \(String(describing: linkedAt))")
        easel.change { $0 = [] }

        let a = EaselItem.text("Alpha", at: CGPoint(x: 100, y: 100)), b = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Artemis", at: CGPoint(x: 100, y: 300))
        canvas.add([a])
        canvas.add([b])
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 30, height: 0), CGSize(width: 30, height: 10), CGSize(width: 40, height: 30)], flags: .command)
        let moved = easel.items[0].frame.origin
        easel.undo()
        record("a drag of three moves is one undo step", moved == CGPoint(x: 200, y: 140) && easel.items[0].frame.origin == a.frame.origin && easel.items.count == 2, "\(moved)")
        easel.redo()
        record("redo puts the drag back", easel.items[0].frame.origin == moved)
        easel.undo()

        // dropped 3 points off the link's left edge, with nothing held, it lands on it
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 3, height: 60)])
        record("a move snaps to another item's edge", easel.items[0].frame.minX == b.frame.minX && easel.items[0].frame.minY == 160, "\(easel.items[0].frame)")
        easel.undo()

        canvas.selection = []
        let onText = menu(at: CGPoint(x: a.frame.midX, y: a.frame.midY), on: canvas), textTitles = onText?.items.map(\.title) ?? []
        record(
            "right-click on an unselected item selects it and offers Cut, Copy, Paste, Duplicate, Delete, Bring to Front, Send to Back",
            canvas.selection == [a.id] && ["Cut", "Copy", "Paste", "Duplicate", "Delete", "Bring to Front", "Send to Back", "Title", "Heading", "Body"].allSatisfy(textTitles.contains)
                && onText?.item(withTitle: "Body")?.state == .on && !textTitles.contains("Open Link"), textTitles.joined(separator: ", "))
        choose("Heading", in: onText)
        let heading = easel.items[0]
        easel.undo()
        record(
            "Heading from the menu resizes the text, one undo step", heading.size == .heading && heading.frame.height > a.frame.height && easel.items[0] == a,
            "\(heading.frame.height)")
        let onLink = CGPoint(x: b.frame.midX, y: b.frame.midY)
        choose("Copy Link", in: menu(at: onLink, on: canvas))
        record("a link's menu copies its address", canvas.pasteboard.string(forType: .string) == b.url?.absoluteString, canvas.pasteboard.string(forType: .string) ?? "nil")
        choose("Send to Back", in: menu(at: onLink, on: canvas))
        let backed = easel.items.first?.id
        easel.undo()
        record("Send to Back from the menu restacks, one undo step", backed == b.id && easel.items == [a, b])
        choose("Delete", in: menu(at: onLink, on: canvas))
        let deleted = easel.items == [a]
        easel.undo()
        record("Delete from the menu removes the item and undo brings it back", deleted && easel.items == [a, b])
        canvas.selection = [a.id]
        let empty = CGPoint(x: 700, y: 50), onCanvas = menu(at: empty, on: canvas), canvasTitles = onCanvas?.items.map(\.title) ?? []
        record(
            "right-click on empty canvas clears the selection and offers Paste, Select All, Add Pictures…, Use Alignment Guides",
            canvas.selection.isEmpty && ["Paste", "Select All", "Add Pictures…", "Use Alignment Guides"].allSatisfy(canvasTitles.contains)
                && onCanvas?.item(withTitle: "Use Alignment Guides")?.state == .on, canvasTitles.joined(separator: ", "))
        choose("Use Alignment Guides", in: onCanvas)
        drag(canvas, from: CGPoint(x: 110, y: 105), by: [CGSize(width: 3, height: 60)])
        let unsnapped = easel.items[0].frame.minX
        easel.undo()
        choose("Use Alignment Guides", in: menu(at: empty, on: canvas))
        record(
            "with alignment guides off, a move doesn't snap", unsnapped == 103 && menu(at: empty, on: canvas)?.item(withTitle: "Use Alignment Guides")?.state == .on,
            "\(unsnapped)")
        canvas.selection = []

        canvas.edit(a.id)
        for typed in ["Alpha b", "Alpha be", "Alpha bet"] {
            (canvas.subviews.compactMap { $0 as? NSTextView }.first)?.string = typed
            canvas.textDidChange(Notification(name: NSText.didChangeNotification))
        }
        canvas.endEditing()
        let typed = easel.items[0].text
        easel.undo()
        record("a run of typing is one undo step", typed == "Alpha bet" && easel.items[0].text == "Alpha", "\(typed ?? "nil") → \(easel.items[0].text ?? "nil")")

        canvas.selection = [a.id, b.id]
        canvas.copyItems()
        canvas.paste()
        record("copied items paste as new items beside the old", easel.items.count == 4 && Set(easel.items.map(\.id)).count == 4)
        canvas.deleteSelection()
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString(" https://artemisbrowser.app/releases ", forType: .string)
        canvas.paste()
        canvas.pasteboard.setString("two words", forType: .string)
        canvas.paste()
        record("a pasted address is a link and other text is text", easel.items.suffix(2).map(\.kind) == ["link", "text"] && easel.items.last?.frame.height ?? 0 > 10)
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setData(png(5000), forType: .png)
        let unpasted = easel.items.count
        canvas.paste()
        await settle(easel, count: unpasted + 1)
        let asset = easel.items.last?.asset ?? "", stored = easel.pictureFile(asset).flatMap { try? Data(contentsOf: $0) }.flatMap(NSBitmapImageRep.init(data:))
        record(
            "a pasted picture is stored by its hash, at most \(EaselDocument.maxSide) px a side",
            asset.hasSuffix(".png") && asset.count == 68 && stored?.pixelsWide == EaselDocument.maxSide && stored?.pixelsHigh == EaselDocument.maxSide / 2,
            "\(asset.prefix(12)) \(stored?.pixelsWide ?? 0)×\(stored?.pixelsHigh ?? 0)")
        // a picture no card shows, so the canvas hasn't decoded it
        let loose = EaselDocument.store(png(3000), in: easel.assets)?.asset ?? ""
        let first = canvas.picture(loose, side: 300)
        let fitted = await decoded(loose, side: 300, on: canvas)?.size
        let meanwhile = canvas.picture(loose, side: 3000)?.size, full = await decoded(loose, side: 3000, on: canvas)?.size
        record(
            "a picture not yet decoded draws its placeholder, and a bigger decode the copy at hand",
            first == nil && meanwhile == CGSize(width: 512, height: 256), "\(meanwhile ?? .zero) while the 3000 px copy decodes")
        record(
            "a picture is decoded at the size its card needs", fitted == CGSize(width: 512, height: 256) && full == CGSize(width: 3000, height: 1500),
            "\(fitted ?? .zero), \(full ?? .zero)")
        let pictureCard = easel.items.last!
        _ = await decoded(asset, side: 720, on: canvas)
        let drawn = canvas.picture(for: pictureCard, side: 720)
        var refreshed = pictureCard
        refreshed.asset = EaselDocument.store(png(2000), in: easel.assets)?.asset
        record("a card given a new picture draws the old one until the new one decodes", drawn != nil && canvas.picture(for: refreshed, side: 720) === drawn)
        // nine of about 32 MB each, which no card shows
        let unseen = (0..<9).compactMap { EaselDocument.store(png(4096 - 2 * $0), in: easel.assets)?.asset }
        for asset in unseen { _ = await decoded(asset, side: 4096, on: canvas) }
        let kept = unseen.filter { canvas.picture($0, side: 4096) != nil }.count
        record(
            "past 256 MB the canvas lets go of pictures no card on screen shows, and keeps the rest",
            kept < unseen.count && canvas.picture(for: pictureCard, side: 720) != nil, "\(kept) of \(unseen.count) unseen kept")
        let picture = easel.items.last!
        canvas.selection = [picture.id]
        drag(canvas, from: CGPoint(x: picture.frame.maxX, y: picture.frame.maxY), by: [CGSize(width: 90, height: 5)])
        let sized = easel.items.last!.frame
        record("a picture resized by a corner keeps its shape", abs(sized.width / sized.height - 2) < 0.01 && abs(sized.width - picture.frame.width - 90) < 1, "\(sized.size)")

        if let (linkCanvas, linkWindow) = stage() {
            linkCanvas.add([.link(URL(string: "https://example.com/")!, title: "A page", at: CGPoint(x: 40, y: 40))])
            // a y-up bitmap places shadows as a window does, and cacheDisplay doesn't; an export draws the back directly
            let size = linkCanvas.bounds.size, light = NSAppearance(named: .aqua)!
            var cachedBacks = 0
            let renders = [false, true].compactMap { exporting -> Data? in
                guard let bitmap = CGContext(
                    data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return nil }
                bitmap.translateBy(x: 0, y: size.height)
                bitmap.scaleBy(x: 1, y: -1)
                linkCanvas.exporting = exporting
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
                light.performAsCurrentDrawingAppearance { linkCanvas.draw(linkCanvas.bounds) }
                NSGraphicsContext.restoreGraphicsState()
                linkCanvas.exporting = false
                if !exporting { cachedBacks = linkCanvas.backs.count }
                return bitmap.makeImage()?.dataProvider?.data as Data?
            }
            let worst = renders.count == 2 && renders[0].count == renders[1].count
                ? zip(renders[0], renders[1]).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } : 255
            record(
                "a link card drawn from its cached back looks as drawn directly", cachedBacks == 1 && worst <= 6,
                "\(cachedBacks) cached, largest channel difference \(worst)")
            linkCanvas.removeFromSuperview()
            linkWindow.close()
        }

        guard let (other, otherWindow) = stage() else { return record("a second easel gives a canvas", false) }
        defer { otherWindow.close() }
        other.pasteboard = canvas.pasteboard
        canvas.selection = [picture.id]
        canvas.copyItems()
        other.easel.change { $0 = (0..<EaselDocument.maxItems).map { .text("\($0)", at: CGPoint(x: 0, y: CGFloat($0) * 30)) } }
        other.paste()
        let crowded = (try? FileManager.default.contentsOfDirectory(atPath: other.easel.assets.path))?.count ?? 0
        record("a paste into a full easel stores none of its pictures", crowded == 0 && other.easel.items.count == EaselDocument.maxItems, "\(crowded) files")
        other.easel.undo()
        canvas.deleteSelection()
        other.paste()
        let pastedAtOnce = other.easel.items.count
        await settle(other.easel, count: 1)
        record("a picture from another easel is stored after the paste returns", pastedAtOnce == 0, "\(pastedAtOnce) at once")
        let pasted = other.easel.items.last, pastedFile = pasted?.asset.flatMap(other.easel.pictureFile)
        let arrived = await decoded(pasted?.asset ?? "", side: 720, on: other)
        record(
            "a picture cut from one easel pastes into another with its file",
            pasted?.kind == "image" && pastedFile.map { FileManager.default.fileExists(atPath: $0.path) } == true && arrived != nil,
            pasted?.asset ?? "nothing pasted")
        easel.undo()

        let viewer = EaselCanvas(easel)
        window.contentView?.addSubview(viewer)
        _ = await decoded(picture.asset ?? "", side: 720, on: viewer)
        weak var viewerPicture: NSImage?
        autoreleasepool { viewerPicture = viewer.picture(picture.asset ?? "", side: 720) }
        let wasDecoded = viewerPicture != nil
        viewer.removeFromSuperview()
        record("a closed canvas lets go of its pictures", wasDecoded && viewerPicture == nil, "decoded \(wasDecoded)")

        let sideways = NSMutableData()
        if let photo = NSBitmapImageRep(data: png(40))?.cgImage, let writer = CGImageDestinationCreateWithData(sideways, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(writer, photo, [kCGImagePropertyOrientation: 6] as CFDictionary)
            CGImageDestinationFinalize(writer)
        }
        let upright = EaselDocument.store(sideways as Data, in: easel.assets)
        record("a photo taken sideways comes in upright", upright?.size == CGSize(width: 20, height: 40), "\(upright?.size ?? .zero)")

        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("https://artemisbrowser.app/download", forType: .URL)
        item.setString("Download Artemis", forType: NSPasteboard.PasteboardType("public.url-name"))
        board.writeObjects([item])
        let landed = canvas.drop(board, at: CGPoint(x: 900, y: 40), from: nil), card = easel.items.last
        record(
            "a dropped link makes a card where it lands, with its title",
            landed && card?.kind == "link" && card?.title == "Download Artemis" && card?.frame.origin == CGPoint(x: 900, y: 40), "\(card?.title ?? "nil")")
        let file = folder.appendingPathComponent("dropped.png")
        try? png(64).write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL, folder.appendingPathComponent("notes.txt") as NSURL])
        let undropped = easel.items.count
        let took = canvas.drop(board, at: CGPoint(x: 900, y: 200), from: nil), right = easel.items.count
        await settle(easel, count: undropped + 1)
        record(
            "a dropped picture file is read after the drop returns, then lands as a picture",
            took && right == undropped && easel.items.last?.kind == "image", "\(right - undropped) at once")
        if let (gone, goneWindow) = stage() {
            let goneFolder = gone.easel.assets.deletingLastPathComponent()
            gone.addPictures(from: [file], at: .zero)
            EaselDocument.forget(gone.easel.id, in: folder)
            try? FileManager.default.removeItem(at: goneFolder)
            try? await Task.sleep(for: .milliseconds(1500))
            goneWindow.close()
            record("a picture landing after its easel was deleted leaves nothing behind", !FileManager.default.fileExists(atPath: goneFolder.path))
        }
        board.clearContents()
        record("a drop with nothing usable is refused", !canvas.drop(board, at: .zero, from: nil))
        board.setString("moved onto itself", forType: .string)
        record("a canvas doesn't take its own drag", !canvas.drop(board, at: .zero, from: canvas))
        easel.undo()
        easel.undo()

        canvas.selection = []
        let all = easel.items.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -EaselCanvas.exportBorder, dy: -EaselCanvas.exportBorder).integral
        let page = canvas.pdf().flatMap { CGDataProvider(data: $0 as CFData) }.flatMap(CGPDFDocument.init)
        let box = page?.page(at: 1)?.getBoxRect(.mediaBox) ?? .zero
        record("the PDF is one page the size of the content", page?.numberOfPages == 1 && box.size == all.size, "\(box.size) for \(all.size)")
        let jpeg = NSBitmapImageRep(data: png(800)).flatMap { $0.representation(using: .jpeg, properties: [:]) }
        if let stored = jpeg.flatMap({ EaselDocument.store($0, in: easel.assets) }) {
            canvas.add([EaselItem.image(asset: stored.asset, size: stored.size, at: CGPoint(x: 100, y: 1200))])
            let dct = canvas.pdf().map { String(decoding: $0, as: UTF8.self).contains("/DCTDecode") } ?? false
            record("a JPEG picture goes into the PDF as JPEG", dct, String(stored.asset.suffix(4)))
            easel.undo()
        } else { record("a JPEG picture goes into the PDF as JPEG", false, "not stored") }
        let shot = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        let paper = shot?.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB), ink = shot.map { rep in
            (0..<rep.pixelsWide).contains { rep.colorAt(x: $0, y: Int((a.frame.midY - all.minY) * 2))?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1 < 0.5 }
        }
        record(
            "the PNG is the content at 2x, dark text on white",
            shot?.pixelsWide == Int(all.width * 2) && shot?.pixelsHigh == Int(all.height * 2) && paper?.brightnessComponent ?? 0 > 0.98 && ink == true,
            "\(shot?.pixelsWide ?? 0)×\(shot?.pixelsHigh ?? 0)")
        canvas.selection = [a.id]
        let one = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        record("with a selection, only it is exported", one?.pixelsWide == Int((a.frame.width + 2 * EaselCanvas.exportBorder).rounded(.up) * 2), "\(one?.pixelsWide ?? 0)")
        canvas.copyPicture()
        record("Copy as Picture puts a PNG on the pasteboard", canvas.pasteboard.data(forType: .png)?.isEmpty == false)

        canvas.selection = []
        let before = easel.items.count
        canvas.tool = .draw(.ink)
        canvas.setInk(.red, weight: 4)
        mouse(.leftMouseDown, CGPoint(x: 1500, y: 100), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 1500, y: 100), on: canvas)
        let clicked = easel.items.count
        drag(canvas, from: CGPoint(x: 1500, y: 100), by: [CGSize(width: 20, height: 10), CGSize(width: 20, height: -30), CGSize(width: 40, height: 60)])
        let stroke = easel.items.last
        easel.undo()
        record(
            "a pen stroke is one undo step, in the chosen colour and weight",
            clicked == before && stroke?.kind == "ink" && stroke?.points?.count == 4 && stroke?.frame == CGRect(x: 1500, y: 80, width: 80, height: 60)
                && stroke?.color == "red" && stroke?.weight == 4 && easel.items.count == before && canvas.tool == .draw(.ink), "\(stroke?.frame ?? .zero)")
        canvas.tool = .draw(.arrow)
        drag(canvas, from: CGPoint(x: 1700, y: 300), by: [CGSize(width: -50, height: -20), CGSize(width: -50, height: -20)])
        let arrow = easel.items.last
        record(
            "an arrow points the way it was dragged, and the tool goes back to Select",
            arrow?.kind == "arrow" && arrow?.points == [CGPoint(x: 1, y: 1), .zero] && arrow?.frame == CGRect(x: 1600, y: 260, width: 100, height: 40)
                && canvas.tool == .select && canvas.selection == [arrow?.id], "\(arrow?.points ?? [])")
        canvas.setInk(.blue)
        record("a colour picked with a drawing selected recolours it", easel.items.last?.color == "blue" && easel.items.last?.weight == 4)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code)
                else { continue }
                type == .keyDown ? canvas.keyDown(with: event) : canvas.keyUp(with: event)
            }
        }
        key(124)
        key(125, .shift)
        let nudged = easel.items.last?.frame.origin
        easel.undo()
        record(
            "arrow keys nudge by 1 point, by 10 with Shift, one undo step a press",
            nudged == CGPoint(x: 1601, y: 270) && easel.items.last?.frame.origin == CGPoint(x: 1601, y: 260), "\(nudged ?? .zero)")
        let deep = EaselItem.text("deep", at: CGPoint(x: 100, y: 3000))
        canvas.add([deep])
        let tall = canvas.content ?? .zero
        key(125, .command)
        let bottom = canvas.toCanvas(CGPoint(x: 0, y: canvas.bounds.maxY)).y
        key(126, .command)
        let top = canvas.toCanvas(.zero).y
        record(
            "⌘↓ and ⌘↑ jump to the bottom and top of the content",
            abs(bottom - tall.maxY - EaselCanvas.margin) < 1 && abs(top - tall.minY + EaselCanvas.margin) < 1 && easel.items.last?.frame == deep.frame,
            "\(bottom), \(top) for \(tall)")
        easel.undo()
        canvas.tool = .draw(.box)
        drag(canvas, from: CGPoint(x: 1500, y: 400), by: [CGSize(width: 120, height: 80)])
        let outline = canvas.png().flatMap(NSBitmapImageRep.init(data:))
        func dot(_ x: CGFloat, _ y: CGFloat) -> NSColor? { outline?.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.deviceRGB) }
        let edge = dot(EaselCanvas.exportBorder + 60, EaselCanvas.exportBorder), middle = dot(EaselCanvas.exportBorder + 60, EaselCanvas.exportBorder + 40)
        record(
            "a box is drawn as an outline in its colour",
            easel.items.last?.kind == "box" && (edge?.blueComponent ?? 0) > 0.8 && (edge?.redComponent ?? 1) < 0.3 && (middle?.brightnessComponent ?? 0) > 0.98,
            "edge \(edge?.description ?? "nil")")
        let shape = easel.items.last!
        func centre() -> NSColor? {
            canvas.png().flatMap(NSBitmapImageRep.init(data:))?
                .colorAt(x: Int((EaselCanvas.exportBorder + 60) * 2), y: Int((EaselCanvas.exportBorder + 40) * 2))?.usingColorSpace(.deviceRGB)
        }
        choose("Fill", in: menu(at: CGPoint(x: 1560, y: 400), on: canvas))
        let tinted = centre()
        record(
            "Fill from the menu fills a box at 75 % of its colour",
            (tinted?.blueComponent ?? 0) > 0.8 && (0.1...0.45).contains(tinted?.redComponent ?? 0), "\(tinted?.description ?? "nil")")
        canvas.selection = []
        mouse(.leftMouseDown, CGPoint(x: 1560, y: 440), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 1560, y: 440), on: canvas)
        record("a filled box is picked anywhere inside", canvas.selection == [shape.id])
        easel.save()
        let written = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let savedShape = (written?["items"] as? [[String: Any]])?.last
        record(
            "a filled box saves as filled and the file stays version 1", savedShape?["filled"] as? Bool == true && written?["version"] as? Int == 1,
            "\(savedShape?["filled"] ?? "no filled key")")
        easel.undo()
        record("Fill is one undo step", (tinted?.blueComponent ?? 0) > 0.8 && centre()?.brightnessComponent ?? 0 > 0.98)
        for _ in 0..<4 { easel.undo() }
        canvas.selection = []
        canvas.tool = .select
        let circled = EaselItem.link(URL(string: "https://artemisbrowser.app/")!, title: "Circled", at: CGPoint(x: 2000, y: 100))
        let loop = (0...32).map { step in
            let turn = CGFloat(step) / 16 * .pi
            return CGPoint(x: circled.frame.midX + (circled.frame.width / 2 + 30) * cos(turn), y: circled.frame.midY + (circled.frame.height / 2 + 30) * sin(turn))
        }
        let level = EaselItem.drawn(.arrow, through: [CGPoint(x: 2000, y: 400), CGPoint(x: 2200, y: 400)], color: .blue, weight: 8)!
        canvas.add([circled, EaselItem.drawn(.ink, through: loop, color: .red, weight: 2)!, level])
        func click(_ at: CGPoint) -> Set<UUID> {
            canvas.selection = []
            mouse(.leftMouseDown, at, on: canvas)
            mouse(.leftMouseUp, at, on: canvas)
            return canvas.selection
        }
        let inside = click(CGPoint(x: circled.frame.midX, y: circled.frame.midY)), above = click(CGPoint(x: 2100, y: 397))
        record("a drawing is picked by its stroke, so what it circles stays clickable", inside == [circled.id] && above == [level.id])
        canvas.selection = [level.id]
        drag(canvas, from: CGPoint(x: 2200, y: 400), by: [CGSize(width: 50, height: 0)])
        let stretched = easel.items.last?.frame
        record("a straight line stretched by its end stays where it was drawn", stretched == CGRect(x: 2000, y: 400, width: 250, height: 1), "\(stretched ?? .zero)")
        easel.undo()
        easel.undo()

        var unknown = EaselItem.text("", at: .zero)
        unknown.kind = "hologram"
        easel.change { $0.append(unknown) }
        easel.save()
        let saved = easel.items
        service.delete("none", in: folder)
        EaselDocument.forget(easel.id, in: folder)
        let reopened = EaselDocument.open(easel.id, in: folder)
        record("an easel reads back as it was saved, unknown kinds included", reopened?.items == saved && saved.count == 6 && saved.last?.kind == "hologram", "\(reopened?.items.count ?? -1) of \(saved.count)")

        try? Data(#"{"version":1,"name":"Bare"}"#.utf8).write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        let bare = EaselDocument.open(easel.id, in: folder)
        record("a file with no items opens empty", bare?.file.name == "Bare" && bare?.items.isEmpty == true)
        let future = Data(#"{"version":99,"name":"Later","items":[],"extra":1}"#.utf8)
        try? future.write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        record("a file from a newer version isn't opened or rewritten", EaselDocument.open(easel.id, in: folder) == nil && (try? Data(contentsOf: json)) == future)

        EaselDocument.forget(easel.id, in: folder)
        var distant = EaselFile(name: "Far")
        distant.items = [.text("far", at: CGPoint(x: 5000, y: 5000))]
        try? JSONEncoder().encode(distant).write(to: json)
        if let far = service.canvas(easel.id, in: folder) as? EaselCanvas {
            far.setFrameSize(CGSize(width: 800, height: 600))
            let middle = far.toCanvas(CGPoint(x: 400, y: 300)), item = far.easel.items[0].frame
            record("an easel opens on its content", abs(middle.x - item.midX) < 1 && abs(middle.y - item.midY) < 1, "\(middle)")
        } else {
            record("an easel opens on its content", false, "no canvas")
        }

        let webView: AnyClass? = NSClassFromString("WKWebView")
        func playerShown() -> Bool { canvas.subviews.contains { view in webView.map { view.isKind(of: $0) } ?? false } }
        /// the poster's video area is black a quarter of the way across, in a PNG of `item` alone at 2x
        func darkPoster(_ png: Data?, _ item: EaselItem) -> Bool {
            let x = EaselCanvas.exportBorder + item.frame.width / 4, y = EaselCanvas.exportBorder + 28 + (item.frame.height - 28) / 2
            let dot = png.flatMap(NSBitmapImageRep.init(data:))?.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.deviceRGB)
            return dot.map { $0.brightnessComponent < 0.1 } ?? false
        }
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString("https://www.youtube.com/watch?v=dQw4w9WgXcQ", forType: .string)
        canvas.paste()
        let video = easel.items.last
        record(
            "a pasted YouTube address is a 16:9 video card that loads nothing",
            video?.kind == "link" && video?.frame.size == CGSize(width: 320, height: 208) && video.map { darkPoster(canvas.png(), $0) } == true && !playerShown(),
            "\(video?.kind ?? "nil") \(video?.frame.size ?? .zero)")
        if let video {
            let title = CGPoint(x: video.frame.midX, y: video.frame.minY + 10), poster = CGPoint(x: video.frame.minX + 60, y: video.frame.maxY - 40)
            canvas.selection = []
            mouse(.leftMouseDown, title, on: canvas)
            mouse(.leftMouseUp, title, on: canvas)
            let titleSelects = canvas.selection == [video.id] && !playerShown()
            drag(canvas, from: poster, by: [CGSize(width: 20, height: 0), CGSize(width: 20, height: 0)])
            let dragged = easel.items.first { $0.id == video.id }?.frame.origin != video.frame.origin && !playerShown()
            key(51)
            let removed = !easel.items.contains { $0.id == video.id } && !playerShown()
            record(
                "a drag from a video card's picture moves it without playing, a click on its title strip selects it, and Delete removes it",
                titleSelects && dragged && removed, "strip selects \(titleSelects), dragged \(dragged), removed \(removed)")
            easel.undo()
            easel.undo()
        }

        /// `text` pasted into a new text box, then a click elsewhere; the box as it is after
        func pasteIntoTextBox(_ text: String) -> (item: EaselItem?, typed: String) {
            canvas.tool = .text
            mouse(.leftMouseDown, CGPoint(x: 4000, y: 4000), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: 4000, y: 4000), on: canvas)
            let id = easel.items.last?.id, field = canvas.subviews.lazy.compactMap { $0 as? NSTextView }.first
            canvas.pasteboard.clearContents()
            canvas.pasteboard.setString(text, forType: .string)
            _ = field?.readSelection(from: canvas.pasteboard)
            canvas.textDidChange(Notification(name: NSText.didChangeNotification))
            let typed = field?.string ?? "no field"
            mouse(.leftMouseDown, CGPoint(x: 4000, y: 4400), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: 4000, y: 4400), on: canvas)
            return (easel.items.first { $0.id == id }, typed)
        }
        let watch = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        let (boxed, boxedText) = pasteIntoTextBox(watch)
        let playable = boxed.flatMap { canvas.videoArea($0) } != nil && boxed?.frame.size == CGSize(width: 320, height: 208)
        easel.undo()
        let unboxed = easel.items.first { $0.id == boxed?.id }
        record(
            "a YouTube address pasted into a text box is a video card once editing ends, and one undo gives the text back",
            playable && boxed?.url?.absoluteString == watch && unboxed?.kind == "text" && unboxed?.text == watch,
            "pasted \(boxedText), then \(boxed?.kind ?? "nil") \(boxed?.frame.size ?? .zero), undone \(unboxed?.kind ?? "nil")")
        let (site, _) = pasteIntoTextBox(" https://artemisbrowser.app/ \n")
        let (words, _) = pasteIntoTextBox("see https://artemisbrowser.app/")
        record(
            "a text box holding only an address is a link card once editing ends, and one with words too stays text",
            site?.kind == "link" && site?.frame.size == CGSize(width: 280, height: 72) && words?.kind == "text",
            "\(site?.kind ?? "nil") \(site?.frame.size ?? .zero), \(words?.kind ?? "nil")")
        if let id = unboxed?.id { canvas.edit(id) }
        mouse(.leftMouseDown, CGPoint(x: 4000, y: 4400), on: canvas)
        mouse(.leftMouseUp, CGPoint(x: 4000, y: 4400), on: canvas)
        let untouched = easel.items.first { $0.id == unboxed?.id }
        record(
            "an address note opened and closed without a change stays text",
            unboxed != nil && untouched?.kind == "text" && untouched?.text == watch, "\(untouched?.kind ?? "nil")")
        easel.change { $0.removeAll { [unboxed?.id, site?.id, words?.id].contains($0.id) } }

        canvas.tool = .text
        canvas.pasteboard.clearContents()
        canvas.pasteboard.setString(watch, forType: .string)
        canvas.paste()
        let pastedCard = easel.items.last, pastedTool = canvas.tool, beforeClick = easel.items.count
        if let strip = pastedCard.map({ CGPoint(x: $0.frame.midX, y: $0.frame.minY + 10) }) {
            mouse(.leftMouseDown, strip, on: canvas)
            mouse(.leftMouseUp, strip, on: canvas)
        }
        let boxedOnClick = easel.items.count != beforeClick || canvas.subviews.contains { $0 is NSTextView }
        canvas.endEditing()
        canvas.tool = .text
        let dropped = canvas.drop(canvas.pasteboard, at: CGPoint(x: 5000, y: 5000), from: nil)
        record(
            "a link pasted or dropped with the Text tool on turns on the Select tool, so a click on its card makes no text box",
            pastedCard?.kind == "link" && pastedTool == .select && !boxedOnClick && dropped && canvas.tool == .select,
            "pasted \(pastedTool), click boxed \(boxedOnClick), dropped \(dropped) \(canvas.tool)")
        easel.change { $0.removeAll { $0.url?.absoluteString == watch } }

        final class Shown { var menu: NSMenu?, titles: [String] = [] }
        /// the titles of the menu a click opens on a text box being typed in, sent through the window as AppKit would
        /// the menu a click of `type` opens on a box being typed in, whether the typing outlived it, and the box's
        /// text after that menu's Paste, if it was enabled
        func typingMenu(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> (titles: [String], typing: Bool, pasted: String?) {
            let typedBox = EaselItem.text("Right-click me", at: canvas.toCanvas(CGPoint(x: 400, y: 300)))
            canvas.add([typedBox])
            canvas.edit(typedBox.id)
            defer {
                canvas.endEditing()
                easel.change { $0.removeAll { $0.id == typedBox.id } }
            }
            let spot = CGPoint(x: typedBox.frame.midX, y: typedBox.frame.midY), shown = Shown()
            let began = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard shown.menu == nil, let menu = note.object as? NSMenu else { return }
                    shown.menu = menu
                    shown.titles = menu.items.map(\.title)
                    DispatchQueue.main.async { menu.cancelTracking() }
                }
            }
            // runs in the menu's nested run loop, or ends a text view's click tracking if no menu came
            let giveUp = Timer(timeInterval: 3, repeats: false) { _ in
                MainActor.assumeIsolated {
                    shown.menu?.cancelTracking()
                    if shown.menu == nil, let up = mouseEvent(.leftMouseUp, spot, on: canvas) { window.postEvent(up, atStart: true) }
                }
            }
            RunLoop.main.add(giveUp, forMode: .common)
            canvas.pasteboard.clearContents()
            canvas.pasteboard.setString("pasted in", forType: .string)
            if canvas.subviews.contains(where: { $0 is NSTextView }), let event = mouseEvent(type, spot, on: canvas, flags: flags) { window.sendEvent(event) }
            giveUp.invalidate()
            NotificationCenter.default.removeObserver(began)
            let typing = canvas.subviews.contains { $0 is NSTextView }
            if let menu = shown.menu, let paste = menu.items.firstIndex(where: { $0.title == "Paste" && $0.isEnabled }) { menu.performActionForItem(at: paste) }
            return (shown.titles.filter { !$0.isEmpty }, typing, easel.items.first { $0.id == typedBox.id }?.text)
        }
        window.orderFront(nil)
        let rightClicked = typingMenu(.rightMouseDown), controlClicked = typingMenu(.leftMouseDown, .control)
        window.orderOut(nil)
        let boxMenu = ["Title", "Heading", "Body", "Duplicate", "Delete"]
        let shaped = { (titles: [String]) in
            titles.prefix(3) == ["Cut", "Copy", "Paste"] && titles.filter { $0 == "Paste" }.count == 1 && boxMenu.allSatisfy(titles.contains)
        }
        record(
            "a right-click or control-click on a text box being typed in opens Cut, Copy and Paste for its text, then the box's menu, and the typing goes on",
            shaped(rightClicked.titles) && shaped(controlClicked.titles) && rightClicked.typing && controlClicked.typing,
            "right-click: \(rightClicked.titles.joined(separator: ", ")), typing \(rightClicked.typing); "
                + "control-click: \(controlClicked.titles.joined(separator: ", ")), typing \(controlClicked.typing)")
        record(
            "Paste from that menu lands in the box", rightClicked.pasted == "pasted in" && controlClicked.pasted == "pasted in",
            "\(rightClicked.pasted ?? "nil"), \(controlClicked.pasted ?? "nil")")

        /// the tool bar's and zoom pill's capsules, without their hosting views' 12-point margins
        func capsules(at width: CGFloat) -> (bar: CGRect, pill: CGRect)? {
            canvas.setFrameSize(CGSize(width: width, height: 600))
            guard let bar = canvas.subviews.first(where: { $0 is NSHostingView<EaselTools> }), let pill = canvas.subviews.first(where: { $0 is NSHostingView<EaselZoom> })
            else { return nil }
            return (bar.frame.insetBy(dx: 12, dy: 12), pill.frame.insetBy(dx: 12, dy: 12))
        }
        let narrow = capsules(at: 420), wide = capsules(at: 800)
        // a linked split pane's link badge: a 31-point square in its top-left corner
        let badge = CGRect(x: 0, y: 0, width: 31, height: 31)
        record(
            "in a narrow pane the zoom pill keeps off the tool bar and a split pane's link badge, and in a wide one it sits beside the bar at the bottom",
            narrow.map { !$0.bar.intersects($0.pill) && !badge.intersects($0.pill) && $0.pill.minY < $0.bar.minY && canvas.bounds.contains($0.pill) } == true
                && wide.map { !$0.bar.intersects($0.pill) && $0.pill.maxY == $0.bar.maxY } == true,
            "narrow \(narrow.map { "\($0.bar) \($0.pill)" } ?? "nil"), wide \(wide.map { "\($0.bar) \($0.pill)" } ?? "nil")")

        let oldID = UUID()
        try? Data(
            #"{"version":1,"name":"Old","items":[{"id":"\#(oldID.uuidString)","kind":"link","frame":[[0,0],[280,72]],"url":"https:\/\/youtu.be\/dQw4w9WgXcQ"}]}"#.utf8
        ).write(to: json)
        EaselDocument.forget(easel.id, in: folder)
        let old = EaselDocument.open(easel.id, in: folder)
        old?.save()
        let resaved = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let oldItem = (resaved?["items"] as? [[String: Any]])?.first
        let oldPoster = (service.canvas(easel.id, in: folder) as? EaselCanvas).flatMap { $0.png() }
        record(
            "an old file's YouTube link opens as a video card and saves as version 1",
            old?.items.count == 1 && old?.items.first?.kind == "link" && old.map { darkPoster(oldPoster, $0.items[0]) } == true
                && resaved?["version"] as? Int == 1 && Set(oldItem?.keys.map { $0 } ?? []) == ["id", "kind", "frame", "url"]
                && oldItem?["id"] as? String == oldID.uuidString,
            "\(oldItem?.keys.sorted() ?? [])")

        guard let (wide, wideWindow) = stage() else { return record("a second easel gives a canvas", false) }
        defer { wideWindow.close() }
        wide.add([.text("west", at: CGPoint(x: -1200, y: 0)), .text("east", at: CGPoint(x: 1800, y: 900))])
        wide.zoomToFit()
        let shown = wide.easel.items.map { CGRect(origin: wide.toView($0.frame.origin), size: CGSize(width: $0.frame.width * wide.zoom, height: $0.frame.height * wide.zoom)) }
        record("Zoom to Fit shows every item", shown.allSatisfy { wide.bounds.contains($0) } && wide.zoom < 1, "zoom \(wide.zoom)")
        wide.setZoom(1)
        for _ in 0..<40 {
            if let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -4000, wheel2: -4000, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                wide.scrollWheel(with: scroll)
            }
        }
        let corner = wide.toCanvas(CGPoint(x: wide.bounds.maxX, y: wide.bounds.maxY)), content = wide.content ?? .zero
        record(
            "panning stops a margin past the content",
            abs(corner.x - content.maxX - EaselCanvas.margin) < 1 && abs(corner.y - content.maxY - EaselCanvas.margin) < 1, "\(corner) for \(content)")
        wide.setZoom(100)
        record("zoom stops at 400 %", wide.zoom == 4)

        wide.easel.change { $0 = (0..<EaselDocument.maxItems).map { EaselItem.text("n", at: CGPoint(x: $0, y: 0)) } }
        wide.add([.text("one too many", at: .zero)])
        record("an easel holds at most \(EaselDocument.maxItems) items", wide.easel.items.count == EaselDocument.maxItems)

        // last in the group: an unbounded build traps here and ends the run
        let farTitle = "an easel saved with far-off frames opens and exports without crashing"
        guard let offEasel = service.create(in: folder) else { return record(farTitle, false, "no easel") }
        var offFile = EaselFile(name: "Far Off")
        offFile.items = [.text("west", at: CGPoint(x: -1e308, y: 0)), .text("east", at: CGPoint(x: 1e308, y: 0))]
        try? JSONEncoder().encode(offFile).write(to: folder.appendingPathComponent(offEasel.id).appendingPathComponent("easel.json"))
        guard let opened = service.canvas(offEasel.id, in: folder) as? EaselCanvas else { return record(farTitle, false, "it didn't open") }
        opened.setFrameSize(CGSize(width: 800, height: 600))
        let frames = opened.easel.items.map(\.frame)
        let held = frames.count == 2 && frames.allSatisfy {
            abs($0.minX) <= 1_000_000 && abs($0.minY) <= 1_000_000 && (1...100_000).contains($0.width) && (1...100_000).contains($0.height)
        }
        var farLive = EaselFile(name: "Far Live"), farShot = EaselItem.text("live", at: .zero)
        farShot.live = EaselLive(
            source: EaselLiveSource(selector: "p", crop: CGRect(x: 0, y: 0, width: 1e308, height: 10), width: 800, fallback: CGRect(x: -1e308, y: 0, width: 1e308, height: 1e308)),
            every: 0, refreshed: Date())
        farLive.items = [farShot]
        let liveRects = (try? JSONEncoder().encode(farLive)).flatMap { try? JSONDecoder().decode(EaselFile.self, from: $0) }?.items.first?.live
            .map { [$0.source.crop, $0.source.fallback] }
        let liveHeld = liveRects?.allSatisfy { abs($0.minX) <= 1_000_000 && $0.width <= 100_000 && $0.height <= 100_000 } == true
        let offPNG = opened.png(), offPDF = opened.pdf()
        let pictured = offPNG.map { NSBitmapImageRep(data: $0).map { $0.pixelsWide > 0 && $0.pixelsHigh > 0 } ?? false } ?? true
        let paged = offPDF.map { NSPDFImageRep(data: $0).map { [$0.bounds.width, $0.bounds.height].allSatisfy(\.isFinite) } ?? false } ?? true
        record(
            farTitle, held && liveHeld && pictured && paged && opened.zoom.isFinite && opened.origin.x.isFinite && opened.origin.y.isFinite,
            "\(frames), live \(liveRects.map { "\($0)" } ?? "unread"), PNG \(offPNG?.count ?? -1) bytes, PDF \(offPDF?.count ?? -1) bytes, zoom \(opened.zoom), origin \(opened.origin)")
    }
}
#endif
