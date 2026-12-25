// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import SwiftUI
import UniformTypeIdentifiers

/// the canvas over an easel's tab: draws the items, and moves, sizes and edits them
final class EaselCanvas: NSView, NSTextViewDelegate {
    enum Tool: Equatable {
        case select, text
        case draw(EaselItem.Kind)
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.1...4
    static let drawKeys: [String: EaselItem.Kind] = ["p": .ink, "r": .box, "o": .oval, "l": .line, "a": .arrow]
    /// how far past its content a canvas pans, in canvas points
    static let margin: CGFloat = 200
    private static let handle: CGFloat = 9, snap: CGFloat = 6
    /// a video card's title strip, over its video, in canvas points
    private static let strip: CGFloat = 28
    private static let guidesOff = "easelsAlignmentGuidesOff"
    private static let pasteType = NSPasteboard.PasteboardType("app.artemis.easel-items")
    private static let assetsType = NSPasteboard.PasteboardType("app.artemis.easel-assets")

    private enum Drag {
        case move(last: CGPoint, start: [UUID: CGRect], total: CGSize)
        case resize(UUID, corner: Int, start: CGRect)
        case marquee(from: CGPoint, kept: Set<UUID>)
        case draw(EaselItem.Kind, [CGPoint])
    }

    let easel: EaselDocument
    let model = EaselChrome()
    private(set) var zoom: CGFloat = 1
    /// the canvas point at the view's top-left corner
    private(set) var origin = CGPoint.zero
    private var opened = false
    var selection: Set<UUID> = [] {
        didSet {
            showInks()
            needsDisplay = true
        }
    }
    var tool = Tool.select {
        didSet {
            model.tool = tool
            showInks()
            window?.invalidateCursorRects(for: self)
        }
    }
    private var drag: Drag?
    /// a video whose picture took a plain mouse-down; it plays if the mouse comes up without dragging
    private var pressedVideo: UUID?
    /// screen points a press on a video's picture travels and still plays it, moving nothing
    private static let playTravel: CGFloat = 3
    private var marquee: CGRect?
    private var guides: (x: CGFloat?, y: CGFloat?) = (nil, nil)
    private var editing: (id: UUID, field: NSTextView, was: String)?
    var pasteboard = NSPasteboard.general
    /// decoded pictures, with the long side each was decoded for; past 256 MB only those of cards on screen stay
    private var pictures: [String: (image: NSImage, long: Int)] = [:]
    /// the asset each card last drew, which it keeps drawing while a new asset decodes
    private var shown: [UUID: String] = [:]
    /// link-card backs (fill, shadow and edge) by size in device pixels and scale; each draw keeps only those it used
    private(set) var backs: [String: NSImage] = [:]
    private var backsUsed: Set<String> = []
    /// pictures being decoded, with the long side each was asked for
    private var decoding: [String: Int] = [:]
    /// while an export paints: pictures come from their stored files, so a JPEG reaches a PDF as JPEG
    var exporting = false
    private var ticker: Timer?
    private lazy var tools = NSHostingView(rootView: EaselTools(model: model))
    private lazy var zoomer = NSHostingView(rootView: EaselZoom(model: model))
    private lazy var inks = NSHostingView(rootView: EaselInks(model: model))
    private(set) lazy var sharer = NSHostingView(rootView: EaselShare(model: model))
    /// the video card the app's player covers
    private var playing: UUID?
    /// the view the app added for `playing`, by identity only
    private var player: ObjectIdentifier?

    init(_ easel: EaselDocument) {
        self.easel = easel
        super.init(frame: .zero)
        clipsToBounds = true
        model.canvas = self
        addSubview(tools)
        addSubview(zoomer)
        addSubview(sharer)
        addSubview(inks)
        inks.isHidden = true
        registerForDraggedTypes(Self.dropTypes)
        documentChanged()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backs = [:]
    }

    override func viewDidMoveToSuperview() {
        easel.watchers[ObjectIdentifier(self)] = superview == nil ? nil : { [weak self] in self?.documentChanged() }
        if superview == nil {
            pictures = [:]
            shown = [:]
            decoding = [:]
            backs = [:]
        }
    }

    override func viewDidMoveToWindow() {
        if window == nil { stopPlaying() }
        ticker?.invalidate()
        ticker = nil
        guard window != nil else { return }
        Task { await easel.refreshLive(from: self, staleOnly: true) }
        let ticker = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.needsDisplay = true
                Task { await self.easel.refreshLive(from: self, staleOnly: true) }
            }
        }
        ticker.tolerance = 10
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    /// `asset` decoded to the power of two at or above a long side of `side` pixels, or as stored when that's smaller.
    /// Short of that, it's decoded off the main thread, and the copy at hand (nil the first time) draws meanwhile
    func picture(_ asset: String, side: CGFloat) -> NSImage? {
        if exporting { return easel.pictureFile(asset).flatMap(NSImage.init(contentsOf:)) }
        let long = min(EaselDocument.maxSide, max(256, 1 << Int(log2(max(side, 1)).rounded(.up))))
        let held = pictures[asset]
        if let held, held.long >= long { return held.image }
        guard decoding[asset] ?? 0 < long, let url = easel.pictureFile(asset) else { return held?.image }
        decoding[asset] = long
        Task {
            let decoded = await Task.detached(priority: .userInitiated) { Self.decode(url, long: long) }.value
            guard decoding[asset] == long else { return }
            // a file that doesn't decode isn't asked for again while the canvas is up
            decoding[asset] = decoded == nil ? .max : nil
            guard let decoded else { return }
            pictures[asset] = (NSImage(cgImage: decoded, size: .zero), long)
            if pictures.values.reduce(0, { $0 + Int($1.image.size.width * $1.image.size.height) * 4 }) > 256 << 20 {
                let onScreen = easel.items.filter { $0.frame.insetBy(dx: -24, dy: -24).intersects(visibleArea) }
                let kept = Set(onScreen.compactMap(\.asset) + onScreen.compactMap { shown[$0.id] })
                pictures = pictures.filter { kept.contains($0.key) }
            }
            needsDisplay = true
        }
        return held?.image
    }

    /// what `item`'s card draws: its picture, or while that decodes the one it drew last
    func picture(for item: EaselItem, side: CGFloat) -> NSImage? {
        guard let asset = item.asset else { return nil }
        if let image = picture(asset, side: side) {
            shown[item.id] = asset
            return image
        }
        return shown[item.id].flatMap { pictures[$0]?.image }
    }

    private nonisolated static func decode(_ url: URL, long: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: long, kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            // premultiplied BGRA draws without a conversion each frame
            let bitmap = CGContext(
                data: nil, width: decoded.width, height: decoded.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: decoded.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        bitmap.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        return bitmap.makeImage()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let bar = tools.fittingSize, zoom = zoomer.fittingSize
        tools.frame = CGRect(x: (newSize.width - bar.width) / 2, y: newSize.height - bar.height, width: bar.width, height: bar.height)
        // beside the tool bar while there's room, else top-left under the 31-point link badge of a linked split pane
        let low = CGRect(x: 0, y: newSize.height - zoom.height, width: zoom.width, height: zoom.height)
        zoomer.frame = low.maxX <= tools.frame.minX ? low : CGRect(origin: CGPoint(x: 0, y: 20), size: zoom)
        let ink = inks.fittingSize
        inks.frame = CGRect(x: (newSize.width - ink.width) / 2, y: tools.frame.minY - ink.height + 16, width: ink.width, height: ink.height)
        let share = sharer.fittingSize
        sharer.frame = CGRect(x: newSize.width - share.width, y: 0, width: share.width, height: share.height)
        if !opened, newSize.width > 0 {
            opened = true
            // an easel that fits where it was made opens as made
            if let content, !bounds.contains(content) { zoomToFit() }
        }
        clampOrigin()
    }

    /// the colours and weights show while a drawing tool is held or something drawn is selected
    private func showInks() {
        var drawing = false
        if case .draw = tool { drawing = true }
        inks.isHidden = !drawing && !easel.items.contains { selection.contains($0.id) && $0.known?.isDrawn == true }
    }

    func setInk(_ color: EaselItem.Ink? = nil, weight: CGFloat? = nil) {
        if let color { model.color = color }
        if let weight { model.weight = weight }
        easel.change { items in
            for index in items.indices where selection.contains(items[index].id) && items[index].known?.isDrawn == true {
                if let color { items[index].color = color.rawValue }
                if let weight { items[index].weight = weight }
            }
        }
        easel.endStep()
    }

    private func documentChanged() {
        selection.formIntersection(easel.items.map(\.id))
        model.canUndo = easel.canUndo
        model.canRedo = easel.canRedo
        model.isEmpty = easel.items.isEmpty
        clampOrigin()
        needsDisplay = true
        placePlayer()
    }

    // MARK: - Geometry

    func toView(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - origin.x) * zoom, y: (point.y - origin.y) * zoom) }

    func toCanvas(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / zoom + origin.x, y: point.y / zoom + origin.y) }

    private func toView(_ rect: CGRect) -> CGRect {
        CGRect(origin: toView(rect.origin), size: CGSize(width: rect.width * zoom, height: rect.height * zoom))
    }

    private func point(_ event: NSEvent) -> CGPoint { toCanvas(convert(event.locationInWindow, from: nil)) }

    /// every item's frame joined; nil on an empty easel
    var content: CGRect? { easel.items.map(\.frame).reduce(nil) { $0?.union($1) ?? $1 } }

    private func clampOrigin() {
        // a drag in progress may carry the view past these bounds until it ends
        guard drag == nil, bounds.width > 0 else { return }
        // the view goes a margin past the content, or as far as still shows all of it, whichever is further
        func held(_ at: CGFloat, _ low: CGFloat, _ high: CGFloat, _ span: CGFloat) -> CGFloat {
            min(max(at, min(low - Self.margin, high - span)), max(high + Self.margin - span, low))
        }
        let view = CGSize(width: bounds.width / zoom, height: bounds.height / zoom)
        origin = content.map { CGPoint(x: held(origin.x, $0.minX, $0.maxX, view.width), y: held(origin.y, $0.minY, $0.maxY, view.height)) } ?? .zero
        model.zoom = zoom
        placeEditor()
        needsDisplay = true
        placePlayer()
    }

    /// zooms about `anchor`, a view point that keeps its canvas point
    func setZoom(_ value: CGFloat, about anchor: CGPoint? = nil) {
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let held = toCanvas(anchor)
        zoom = min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        origin = CGPoint(x: held.x - anchor.x / zoom, y: held.y - anchor.y / zoom)
        clampOrigin()
    }

    /// the largest zoom up to 100 % that shows everything
    func zoomToFit() {
        guard let content, bounds.width > 0 else { return setZoom(1) }
        let area = content.insetBy(dx: -40, dy: -40)
        zoom = min(max(min(bounds.width / area.width, bounds.height / area.height, 1), Self.zoomRange.lowerBound), 1)
        origin = CGPoint(x: area.midX - bounds.width / zoom / 2, y: area.midY - bounds.height / zoom / 2)
        clampOrigin()
    }

    /// the next free spot for something new: under the content, or the view's top-left on an empty easel
    var landing: CGPoint {
        guard let content else { return CGPoint(x: origin.x + 60, y: origin.y + 60) }
        return CGPoint(x: content.minX, y: content.maxY + 24)
    }

    // MARK: - Drawing

    /// the part of the board the view shows, in board points
    private var visibleArea: CGRect { CGRect(origin: origin, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom)) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawDots(in: dirtyRect)
        if easel.items.isEmpty, editing == nil {
            let hint = NSAttributedString(
                string: "Drag in links and pictures, paste, or press T to write.",
                attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.tertiaryLabelColor])
            hint.draw(at: CGPoint(x: bounds.midX - hint.size().width / 2, y: bounds.midY - 10))
        }
        context.saveGState()
        context.scaleBy(x: zoom, y: zoom)
        context.translateBy(x: -origin.x, y: -origin.y)
        backsUsed = []
        for item in easel.items where item.frame.insetBy(dx: -24, dy: -24).intersects(visibleArea) && item.id != editing?.id { draw(item, in: context) }
        backs = backs.filter { backsUsed.contains($0.key) }
        if case .draw(let kind, let points) = drag, let sketch = EaselItem.drawn(kind, through: points, color: model.color, weight: model.weight) {
            draw(sketch, in: context)
        }
        context.restoreGState()
        for item in easel.items where item.live != nil && item.id != editing?.id { drawBadge(item) }
        drawSelection()
    }

    /// in view points, so it reads at any zoom; pictures exported leave it out
    private func drawBadge(_ item: EaselItem) {
        guard let live = item.live else { return }
        let card = toView(item.frame), failed = live.failure != nil
        guard card.width >= 60, card.height >= 30, card.intersects(bounds) else { return }
        let label = NSAttributedString(
            string: live.badge,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: failed ? NSColor.white : NSColor.secondaryLabelColor,
                .paragraphStyle: Self.oneLine,
            ])
        let size = label.size()
        let pill = CGRect(x: card.minX + 8, y: card.minY + 8, width: min(ceil(size.width) + 16, card.width - 16), height: ceil(size.height) + 6)
        (failed ? NSColor.systemOrange : NSColor.windowBackgroundColor.withAlphaComponent(0.85)).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        label.draw(with: pill.insetBy(dx: 8, dy: 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawDots(in dirty: CGRect) {
        let step = 24 * zoom
        guard step >= 12 else { return }
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        var y = (-origin.y * zoom).truncatingRemainder(dividingBy: step)
        while y < dirty.maxY {
            var x = (-origin.x * zoom).truncatingRemainder(dividingBy: step)
            while x < dirty.maxX {
                if x >= dirty.minX - 2, y >= dirty.minY - 2 { CGRect(x: x - 1, y: y - 1, width: 2, height: 2).fill() }
                x += step
            }
            y += step
        }
    }

    func draw(_ item: EaselItem, in context: CGContext) {
        let frame = item.frame
        let card = NSBezierPath(roundedRect: frame, xRadius: Radius.card, yRadius: Radius.card)
        switch item.known {
        case .text:
            item.attributed.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
        case .image:
            context.saveGState()
            card.addClip()
            if let picture = picture(for: item, side: Self.longSide(of: frame, in: context)) {
                // the layer keeps the scaled draw off Core Graphics' slow path for a rounded clip
                context.beginTransparencyLayer(in: frame, auxiliaryInfo: nil)
                picture.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
                context.endTransparencyLayer()
            } else {
                NSColor.quaternaryLabelColor.setFill()
                frame.fill()
            }
            context.restoreGState()
        case .link:
            drawBack(of: card, in: frame, context: context)
            if let url = item.url, Easels.host.easels.isVideo(url) {
                let (strip, video) = frame.divided(atDistance: Self.strip, from: .minYEdge)
                let line = NSMutableAttributedString(
                    string: item.title?.isEmpty == false ? item.title! + "  " : "",
                    attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor])
                line.append(NSAttributedString(string: url.host() ?? "", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
                line.addAttribute(.paragraphStyle, value: Self.oneLine, range: NSRange(location: 0, length: line.length))
                line.draw(with: strip.insetBy(dx: 10, dy: 6), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                context.saveGState()
                card.addClip()
                NSColor.black.setFill()
                video.fill()
                context.restoreGState()
                let glyph = CGRect(x: video.midX - 22, y: video.midY - 22, width: 44, height: 44), triangle = NSBezierPath()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: glyph).fill()
                triangle.move(to: CGPoint(x: glyph.midX - 6, y: glyph.midY - 9))
                triangle.line(to: CGPoint(x: glyph.midX + 10, y: glyph.midY))
                triangle.line(to: CGPoint(x: glyph.midX - 6, y: glyph.midY + 9))
                triangle.close()
                NSColor.black.setFill()
                triangle.fill()
                break
            }
            var text = frame.insetBy(dx: 14, dy: 12)
            if item.asset != nil {
                let thumb = CGRect(x: frame.minX, y: frame.minY, width: frame.height, height: frame.height)
                context.saveGState()
                card.addClip()
                // twice the square's side keeps the middle of a picture up to 2:1 sharp
                if let picture = picture(for: item, side: 2 * Self.longSide(of: thumb, in: context)) {
                    picture.draw(in: thumb, from: Self.centreSquare(of: picture.size), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    NSColor.quaternaryLabelColor.setFill()
                    thumb.fill()
                }
                context.restoreGState()
                text = CGRect(x: thumb.maxX + 14, y: text.minY, width: frame.maxX - thumb.maxX - 28, height: text.height)
            }
            let title = NSAttributedString(
                string: item.title?.isEmpty == false ? item.title! : item.url?.absoluteString ?? "",
                attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: Self.oneLine])
            title.draw(with: CGRect(x: text.minX, y: text.minY, width: text.width, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            let host = NSAttributedString(
                string: item.url?.host() ?? "",
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: Self.oneLine])
            host.draw(with: CGRect(x: text.minX, y: text.minY + 24, width: text.width, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        case .ink, .box, .oval, .line, .arrow:
            let ink = (EaselItem.Ink(rawValue: item.color ?? "") ?? .ink).color
            if item.filled == true {
                ink.withAlphaComponent(0.75).setFill()
                item.path.fill()
            }
            ink.setStroke()
            item.path.stroke()
        case nil: break
        }
    }

    private static let oneLine: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// a link card's fill, shadow and edge; outside an export, one rendering per card size, drawn on whole device pixels
    private func drawBack(of card: NSBezierPath, in frame: CGRect, context: CGContext) {
        let scale = abs(context.convertToDeviceSpace(CGSize(width: 1, height: 1)).width)
        let width = (frame.width * scale).rounded(), height = (frame.height * scale).rounded()
        // device pixels per view point, which the shadow is measured in; a window lifts it towards the top of the screen
        let base = scale / zoom, margin = (14 * base).rounded(.up), key = "\(width)x\(height)@\(scale)"
        guard !exporting, width * height <= 1_048_576 else { return Self.paintBack(card, base: 1, edge: 0.5, in: context) }
        if backs[key] == nil,
            let bitmap = CGContext(
                data: nil, width: Int(width + 2 * margin), height: Int(height + 2 * margin), bitsPerComponent: 8, bytesPerRow: 0,
                space: context.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
            let radius = Radius.card * scale, rect = CGRect(x: margin, y: margin, width: width, height: height)
            Self.paintBack(NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius), base: base, edge: 0.5 * scale, in: bitmap)
            NSGraphicsContext.restoreGraphicsState()
            backs[key] = bitmap.makeImage().map { NSImage(cgImage: $0, size: .zero) }
        }
        guard let back = backs[key] else { return Self.paintBack(card, base: 1, edge: 0.5, in: context) }
        backsUsed.insert(key)
        let device = context.convertToDeviceSpace(frame).standardized
        let snapped = CGRect(x: device.minX.rounded() - margin, y: device.minY.rounded() - margin, width: width + 2 * margin, height: height + 2 * margin)
        back.draw(in: context.convertToUserSpace(snapped).standardized, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// `base` device pixels per unit of the context's base space
    private static func paintBack(_ card: NSBezierPath, base: CGFloat, edge: CGFloat, in context: CGContext) {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: base), blur: 6 * base, color: NSColor.black.withAlphaComponent(0.12).cgColor)
        NSColor.controlBackgroundColor.setFill()
        card.fill()
        context.restoreGState()
        NSColor.separatorColor.setStroke()
        card.lineWidth = edge
        card.stroke()
    }

    private static func longSide(of rect: CGRect, in context: CGContext) -> CGFloat {
        let device = context.convertToDeviceSpace(rect).size
        return max(abs(device.width), abs(device.height))
    }

    private static func centreSquare(of size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    private func drawSelection() {
        NSColor.controlAccentColor.setStroke()
        for item in easel.items where selection.contains(item.id) {
            let outline = NSBezierPath(rect: toView(item.frame).insetBy(dx: -2, dy: -2))
            outline.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 3 : 1.5
            outline.stroke()
        }
        if let only = resizable {
            for corner in 0..<4 {
                let knob = NSBezierPath(ovalIn: handleRect(corner, of: only.frame))
                NSColor.white.setFill()
                knob.fill()
                knob.lineWidth = 1.5
                knob.stroke()
            }
        }
        if let marquee {
            let box = toView(marquee)
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            box.fill()
            NSBezierPath(rect: box).stroke()
        }
        NSColor.systemPink.setFill()
        if let x = guides.x { CGRect(x: toView(CGPoint(x: x, y: 0)).x - 0.5, y: 0, width: 1, height: bounds.height).fill() }
        if let y = guides.y { CGRect(x: 0, y: toView(CGPoint(x: 0, y: y)).y - 0.5, width: bounds.width, height: 1).fill() }
    }

    /// the one selected item, which shows corner handles
    private var resizable: EaselItem? { selection.count == 1 ? easel.items.first { selection.contains($0.id) } : nil }

    /// corners run top-left, top-right, bottom-left, bottom-right; in view points
    private func handleRect(_ corner: Int, of frame: CGRect) -> CGRect {
        let box = toView(frame).insetBy(dx: -2, dy: -2)
        let centre = CGPoint(x: corner % 2 == 0 ? box.minX : box.maxX, y: corner < 2 ? box.minY : box.maxY)
        return CGRect(x: centre.x - Self.handle / 2, y: centre.y - Self.handle / 2, width: Self.handle, height: Self.handle)
    }

    override func resetCursorRects() {
        switch tool {
        case .select: break
        case .text: addCursorRect(bounds, cursor: .iBeam)
        case .draw: addCursorRect(bounds, cursor: .crosshair)
        }
    }

    // MARK: - Mouse

    private func item(at point: CGPoint) -> EaselItem? { easel.items.last { $0.known != nil && $0.contains(point, slop: 4 / zoom) } }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        endEditing()
        let at = point(event), inView = convert(event.locationInWindow, from: nil)
        if tool == .text {
            tool = .select
            let made = EaselItem.text("", at: at)
            easel.change { $0.append(made) }
            selection = [made.id]
            return edit(made.id)
        }
        if case .draw(let kind) = tool {
            selection = []
            drag = .draw(kind, [at])
            return
        }
        let plain = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.shift, .option, .command, .control])
        pressedVideo = item(at: at).flatMap { plain && videoArea($0)?.contains(inView) == true ? $0.id : nil }
        if let only = resizable, let corner = (0..<4).first(where: { handleRect($0, of: only.frame).insetBy(dx: -4, dy: -4).contains(inView) }) {
            drag = .resize(only.id, corner: corner, start: only.frame)
            return
        }
        guard let hit = item(at: at) else {
            if !event.modifierFlags.contains(.shift) { selection = [] }
            drag = .marquee(from: at, kept: selection)
            return
        }
        if event.clickCount == 2 { return open(hit, flags: event.modifierFlags) }
        if event.modifierFlags.contains(.shift) {
            selection.formSymmetricDifference([hit.id])
        } else if !selection.contains(hit.id) {
            selection = [hit.id]
        }
        guard selection.contains(hit.id) else { return }
        if event.modifierFlags.contains(.option) { duplicate(offset: .zero) }
        drag = .move(last: at, start: Dictionary(uniqueKeysWithValues: easel.items.filter { selection.contains($0.id) }.map { ($0.id, $0.frame) }), total: .zero)
    }

    override func mouseDragged(with event: NSEvent) {
        let at = point(event)
        switch drag {
        case .move(_, let start, _):
            guard case .move(let last, _, var total) = drag else { return }
            total.width += at.x - last.x
            total.height += at.y - last.y
            // a press on a video's picture moves nothing while it can still play, and once past that never plays
            if pressedVideo != nil {
                if hypot(total.width, total.height) * zoom < Self.playTravel {
                    drag = .move(last: at, start: start, total: total)
                    return
                }
                pressedVideo = nil
            }
            var shift = total
            if event.modifierFlags.contains(.shift) {
                if abs(shift.width) > abs(shift.height) { shift.height = 0 } else { shift.width = 0 }
            }
            if !event.modifierFlags.contains(.command), !UserDefaults.standard.bool(forKey: Self.guidesOff) {
                shift = snapped(shift, moving: start)
            } else {
                guides = (nil, nil)
            }
            easel.change(merging: "move") { items in
                for index in items.indices {
                    if let frame = start[items[index].id] { items[index].frame.origin = CGPoint(x: frame.minX + shift.width, y: frame.minY + shift.height) }
                }
            }
            drag = .move(last: at, start: start, total: total)
        case .resize(let id, let corner, let start):
            let item = easel.items.first { $0.id == id }, keep = (item?.known == .image) != event.modifierFlags.contains(.shift)
            var start = start
            // a live refresh may have changed the picture's shape mid-drag
            if keep, let item, item.live != nil, item.frame.width > 0 { start.size.height = start.width * item.frame.height / item.frame.width }
            let frame = Self.resized(start, corner: corner, to: at, keepingShape: keep, least: item?.points == nil ? 24 : 1)
            easel.change(merging: "resize") { items in
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index].frame = frame
                items[index].fitText()
            }
        case .marquee(let from, let kept):
            let box = CGRect(x: min(from.x, at.x), y: min(from.y, at.y), width: abs(at.x - from.x), height: abs(at.y - from.y))
            marquee = box
            selection = kept.union(easel.items.filter { $0.known != nil && $0.frame.intersects(box) }.map(\.id))
        case .draw(let kind, let points):
            drag = .draw(kind, kind == .ink ? points + [at] : [points[0], at])
            needsDisplay = true
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case .move(_, _, let total) = drag, hypot(total.width, total.height) * zoom < Self.playTravel, let video = easel.items.first(where: { $0.id == pressedVideo }) {
            selection = [video.id]
            play(video)
        }
        pressedVideo = nil
        if case .draw(let kind, let points) = drag, let first = points.first, points.contains(where: { hypot($0.x - first.x, $0.y - first.y) > 3 }),
            let made = EaselItem.drawn(kind, through: points, color: model.color, weight: model.weight)
        {
            add([made])
            if kind == .ink { selection = [] } else { tool = .select }
        }
        drag = nil
        marquee = nil
        guides = (nil, nil)
        easel.endStep()
        clampOrigin()
    }

    /// `start` dragged by its `corner` to `point`, never under `least` points a side
    static func resized(_ start: CGRect, corner: Int, to point: CGPoint, keepingShape: Bool, least: CGFloat) -> CGRect {
        let fixed = CGPoint(x: corner % 2 == 0 ? start.maxX : start.minX, y: corner < 2 ? start.maxY : start.minY)
        var size = CGSize(width: max(abs(point.x - fixed.x), least), height: max(abs(point.y - fixed.y), least))
        if keepingShape, start.width > 0, start.height > 0 {
            let scale = max(size.width / start.width, size.height / start.height)
            size = CGSize(width: start.width * scale, height: start.height * scale)
        }
        return CGRect(x: corner % 2 == 0 ? fixed.x - size.width : fixed.x, y: corner < 2 ? fixed.y - size.height : fixed.y, width: size.width, height: size.height)
    }

    /// `shift` nudged so the moving items' edges or centre meet another item's, with the guide lines to show
    private func snapped(_ shift: CGSize, moving start: [UUID: CGRect]) -> CGSize {
        guard let box = start.values.reduce(nil, { $0?.union($1) ?? $1 })?.offsetBy(dx: shift.width, dy: shift.height) else { return shift }
        let others = easel.items.filter { start[$0.id] == nil && $0.known != nil }.map(\.frame)
        func nearest(_ mine: [CGFloat], _ theirs: [CGFloat]) -> (delta: CGFloat, line: CGFloat)? {
            mine.flatMap { m in theirs.map { (delta: $0 - m, line: $0) } }.filter { abs($0.delta) <= Self.snap / zoom }.min { abs($0.delta) < abs($1.delta) }
        }
        let x = nearest([box.minX, box.midX, box.maxX], others.flatMap { [$0.minX, $0.midX, $0.maxX] })
        let y = nearest([box.minY, box.midY, box.maxY], others.flatMap { [$0.minY, $0.midY, $0.maxY] })
        guides = (x?.line, y?.line)
        return CGSize(width: shift.width + (x?.delta ?? 0), height: shift.height + (y?.delta ?? 0))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            return setZoom(zoom * exp(event.scrollingDeltaY * 0.01), about: convert(event.locationInWindow, from: nil))
        }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        origin.x -= event.scrollingDeltaX * scale / zoom
        origin.y -= event.scrollingDeltaY * scale / zoom
        clampOrigin()
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), about: convert(event.locationInWindow, from: nil))
    }

    // MARK: - Live captures

    private static let intervals: [(title: String, every: Int)] = [
        ("Every 15 Minutes", 900), ("Every Hour", 3600), ("Every Day", 86400), ("Only When Asked", 0),
    ]

    @objc private func refreshChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        Task { await easel.refreshLive(from: self, staleOnly: false, only: id) }
    }

    @objc private func everyChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        easel.change { items in
            if let index = items.firstIndex(where: { $0.id == id }) { items[index].live?.every = TimeInterval(sender.tag) }
        }
        easel.endStep()
    }

    @objc private func stillChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        easel.change { items in
            if let index = items.firstIndex(where: { $0.id == id }) { items[index].live = nil }
        }
        easel.endStep()
    }

    // MARK: - Items

    func open(_ item: EaselItem, flags: NSEvent.ModifierFlags = []) {
        switch item.known {
        case .text: edit(item.id)
        case .link, .image: if let url = item.url { Easels.host.easels.open(url, from: self, flags: flags) }
        default: break
        }
    }

    /// the part of a video card the app's player covers, in view points; nil for any other item
    func videoArea(_ item: EaselItem) -> CGRect? {
        guard item.known == .link, let url = item.url, Easels.host.easels.isVideo(url) else { return nil }
        return toView(item.frame).divided(atDistance: Self.strip * zoom, from: .minYEdge).remainder
    }

    /// a video link still at a link card's size takes a video card's
    static func fitted(_ item: EaselItem) -> EaselItem {
        guard item.known == .link, item.frame.size == CGSize(width: 280, height: 72), let url = item.url, Easels.host.easels.isVideo(url) else { return item }
        var item = item
        item.frame.size = CGSize(width: 320, height: 208)
        return item
    }

    private func play(_ item: EaselItem) {
        guard playing != item.id, let url = item.url else { return }
        if Self.fitted(item).frame != item.frame {
            easel.change { items in
                if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = Self.fitted(items[index]) }
            }
        }
        guard let item = easel.items.first(where: { $0.id == item.id }), let area = videoArea(item), area.intersects(bounds) else { return }
        let shown = Set(subviews.map(ObjectIdentifier.init))
        guard Easels.host.easels.play(url, in: self, frame: area) else { return }
        playing = item.id
        player = subviews.lazy.map(ObjectIdentifier.init).first { !shown.contains($0) }
    }

    /// keeps the player on its card; stops it once the card is gone or out of view
    private func placePlayer() {
        guard let playing else { return }
        guard let item = easel.items.first(where: { $0.id == playing }), let area = videoArea(item), area.intersects(bounds) else { return stopPlaying() }
        Easels.host.easels.movePlayer(in: self, frame: area)
    }

    private func stopPlaying() {
        playing = nil
        Easels.host.easels.stopPlayer(in: self)
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if ObjectIdentifier(subview) == player {
            playing = nil
            player = nil
        }
    }

    func add(_ items: [EaselItem]) {
        guard !items.isEmpty else { return }
        var room = EaselDocument.maxLive - easel.liveCount
        let items = items.map { item in
            var item = Self.fitted(item)
            if item.live != nil { if room > 0 { room -= 1 } else { item.live = nil } }
            return item
        }
        easel.change { $0 += items }
        selection = Set(items.map(\.id).filter { id in easel.items.contains { $0.id == id } })
        if tool == .text { tool = .select }
    }

    @objc func deleteSelection() {
        closeEdit()
        let doomed = selection
        easel.change { $0.removeAll { doomed.contains($0.id) } }
    }

    func duplicate(offset: CGSize = CGSize(width: 16, height: 16)) {
        let copies = easel.items.filter { selection.contains($0.id) }.map { item in
            var copy = item
            copy.id = UUID()
            copy.frame = copy.frame.offsetBy(dx: offset.width, dy: offset.height)
            return copy
        }
        add(copies)
    }

    func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        let moving = selection
        easel.change(merging: "nudge") { items in
            for index in items.indices where moving.contains(items[index].id) { items[index].frame = items[index].frame.offsetBy(dx: dx, dy: dy) }
        }
    }

    /// ⇧⌘F and ⇧⌘B: the selection goes over or under everything else, keeping its own order
    func restack(front: Bool) {
        let moving = selection
        easel.change { items in
            let picked = items.filter { moving.contains($0.id) }, rest = items.filter { !moving.contains($0.id) }
            items = front ? rest + picked : picked + rest
        }
    }

    @objc func choosePictures() {
        let panel = Self.preparedPanel(for: "NSNavPanelExpandedSizeForOpenMode") { NSOpenPanel() }
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self, weak panel] answer in
            if answer == .OK, let self, let urls = panel?.urls { addPictures(from: urls, at: landing) }
        }
    }

    @objc private func cut() {
        copyItems()
        deleteSelection()
    }

    @objc private func selectEverything() { selection = Set(easel.items.filter { $0.known != nil }.map(\.id)) }

    // MARK: - Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let at = point(event), menu = NSMenu()
        @discardableResult func add(_ title: String, _ action: Selector, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.keyEquivalentModifierMask = mask
            entry.target = self
            return entry
        }
        // on the box being typed in the typing goes on: its text's Cut, Copy and Paste lead the box's menu
        let inView = convert(event.locationInWindow, from: nil)
        let typed = editing.flatMap { editing in
            easel.items.first { $0.id == editing.id && ($0.contains(at, slop: 0) || editing.field.frame.contains(inView)) }
        }
        if let field = editing?.field, typed != nil {
            add("Cut", #selector(NSText.cut(_:)), "x").target = field
            add("Copy", #selector(NSText.copy(_:)), "c").target = field
            add("Paste", #selector(NSText.paste(_:)), "v").target = field
            menu.addItem(.separator())
        } else {
            window?.makeFirstResponder(self)
            endEditing()
        }
        guard let hit = typed ?? item(at: at) else {
            selection = []
            add("Paste", #selector(paste), "v")
            add("Select All", #selector(selectEverything), "a")
            add("Add Pictures…", #selector(choosePictures))
            menu.addItem(.separator())
            add("Use Alignment Guides", #selector(guidesChosen)).state = UserDefaults.standard.bool(forKey: Self.guidesOff) ? .off : .on
            return menu
        }
        if !selection.contains(hit.id) { selection = [hit.id] }
        if let url = hit.url {
            if videoArea(hit) != nil {
                add(playing == hit.id ? "Stop Video" : "Play Video", #selector(videoChosen)).representedObject = hit.id
                menu.addItem(.separator())
            }
            add("Open Link", #selector(openLinkChosen)).representedObject = url
            add("Copy Link", #selector(copyLinkChosen)).representedObject = url
            menu.addItem(.separator())
        }
        if let live = hit.live {
            add("Refresh Now", #selector(refreshChosen)).representedObject = hit.id
            let every = NSMenu()
            for (title, seconds) in Self.intervals {
                let entry = every.addItem(withTitle: title, action: #selector(everyChosen), keyEquivalent: "")
                entry.target = self
                entry.representedObject = hit.id
                entry.tag = seconds
                entry.state = TimeInterval(seconds) == live.every ? .on : .off
            }
            menu.addItem(withTitle: "Refresh", action: nil, keyEquivalent: "").submenu = every
            add("Make Still", #selector(stillChosen)).representedObject = hit.id
            menu.addItem(.separator())
        }
        if typed == nil {
            add("Cut", #selector(cut), "x")
            add("Copy", #selector(copyItems), "c")
            add("Paste", #selector(paste), "v")
        }
        add("Duplicate", #selector(duplicateChosen), "d")
        add("Delete", #selector(deleteSelection), "\u{8}", [])
        menu.addItem(.separator())
        add("Bring to Front", #selector(frontChosen), "f", [.command, .shift])
        add("Send to Back", #selector(backChosen), "b", [.command, .shift])
        let picked = easel.items.filter { selection.contains($0.id) }, shapes = picked.filter { $0.known == .box || $0.known == .oval }
        if picked.allSatisfy({ $0.known == .text }) {
            menu.addItem(.separator())
            for size in EaselItem.TextSize.allCases {
                let entry = add(size.rawValue.capitalized, #selector(sizeChosen))
                entry.representedObject = size.rawValue
                entry.state = picked.allSatisfy { ($0.size ?? .body) == size } ? .on : .off
            }
        } else if !shapes.isEmpty {
            menu.addItem(.separator())
            add("Fill", #selector(fillChosen)).state = shapes.allSatisfy { $0.filled == true } ? .on : .off
        }
        return menu
    }

    @objc private func duplicateChosen() {
        closeEdit()
        duplicate()
    }

    @objc private func frontChosen() {
        closeEdit()
        restack(front: true)
    }

    @objc private func backChosen() {
        closeEdit()
        restack(front: false)
    }

    /// a box item chosen from the menu of a box being typed in acts once the typing is over
    private func closeEdit() {
        guard editing != nil else { return }
        window?.makeFirstResponder(self)
        endEditing()
    }

    @objc private func videoChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        if playing == id { return stopPlaying() }
        if let item = easel.items.first(where: { $0.id == id }) { play(item) }
    }

    @objc private func openLinkChosen(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { Easels.host.easels.open(url, from: self, flags: []) }
    }

    @objc private func copyLinkChosen(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        pasteboard.setString(url.absoluteString, forType: .string)
    }

    @objc private func sizeChosen(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? String).flatMap(EaselItem.TextSize.init(rawValue:)) else { return }
        closeEdit()
        easel.change { items in
            for index in items.indices where selection.contains(items[index].id) && items[index].known == .text {
                items[index].size = size
                items[index].fitText()
            }
        }
    }

    @objc private func fillChosen() {
        let shape = { (item: EaselItem) in self.selection.contains(item.id) && (item.known == .box || item.known == .oval) }
        let on = !easel.items.filter(shape).allSatisfy { $0.filled == true }
        easel.change { items in
            for index in items.indices where shape(items[index]) { items[index].filled = on ? true : nil }
        }
    }

    @objc private func guidesChosen() {
        let defaults = UserDefaults.standard
        defaults.bool(forKey: Self.guidesOff) ? defaults.removeObject(forKey: Self.guidesOff) : defaults.set(true, forKey: Self.guidesOff)
    }

    // MARK: - Copy and paste

    @objc func copyItems() {
        let items = easel.items.filter { selection.contains($0.id) }
        guard !items.isEmpty, let data = try? JSONEncoder().encode(items) else { return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: Self.pasteType)
        var files: [String: Data] = [:]
        for asset in Set(items.compactMap(\.asset)) { files[asset] = easel.pictureFile(asset).flatMap { try? Data(contentsOf: $0) } }
        if !files.isEmpty, let packed = try? PropertyListEncoder().encode(files) { pasteboard.setData(packed, forType: Self.assetsType) }
        let words = items.compactMap { $0.known == .link ? $0.url?.absoluteString : $0.text }
        if !words.isEmpty { pasteboard.setString(words.joined(separator: "\n"), forType: .string) }
    }

    /// easel items as they were, pictures from another easel stored here off the main thread first,
    /// else whatever `take` makes of the pasteboard; nothing when the easel has no room for them all
    @objc func paste() {
        guard let data = pasteboard.data(forType: Self.pasteType), let items = (try? JSONDecoder().decode([EaselItem].self, from: data))?.map(\.bounded) else {
            take(pasteboard, at: landing)
            return
        }
        guard easel.items.count + items.count <= EaselDocument.maxItems else { return NSSound.beep() }
        let place: ([String: String]) -> Void = { [weak self] stored in
            self?.add(items.compactMap { item in
                var copy = item
                copy.id = UUID()
                copy.frame = copy.frame.offsetBy(dx: 16, dy: 16)
                if let asset = item.asset, let moved = stored[asset] { copy.asset = moved.isEmpty ? nil : moved }
                return copy.known == .image && copy.asset == nil ? nil : copy
            })
        }
        let missing = Set(items.compactMap(\.asset)).filter { easel.pictureFile($0).map { !FileManager.default.fileExists(atPath: $0.path) } ?? true }
        guard !missing.isEmpty else { return place([:]) }
        let packed = pasteboard.data(forType: Self.assetsType), assets = easel.assets
        Task {
            place(await Task.detached(priority: .userInitiated) {
                let files = packed.flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
                return Dictionary(uniqueKeysWithValues: missing.map { ($0, files[$0].flatMap { EaselDocument.store($0, in: assets) }?.asset ?? "") })
            }.value)
        }
    }

    /// `text` as a web address, when it is nothing else
    static func address(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil
        else { return nil }
        return url
    }

    // MARK: - Text editing

    func edit(_ id: UUID) {
        endEditing()
        guard let item = easel.items.first(where: { $0.id == id }), item.known == .text else { return }
        let field = EaselField()
        field.delegate = self
        field.isRichText = false
        field.drawsBackground = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.allowsUndo = true
        field.string = item.text ?? ""
        addSubview(field, positioned: .below, relativeTo: tools)
        editing = (id, field, field.string)
        placeEditor()
        window?.makeFirstResponder(field)
        field.selectAll(nil)
        needsDisplay = true
    }

    private func placeEditor() {
        guard let editing, let item = easel.items.first(where: { $0.id == editing.id }) else { return }
        let font = (item.size ?? .body).font
        editing.field.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * zoom)
        editing.field.textColor = .labelColor
        var frame = toView(item.frame)
        frame.size.height = max(frame.height, 20 * zoom)
        editing.field.frame = frame
    }

    func textDidChange(_ notification: Notification) {
        guard let editing else { return }
        let text = editing.field.string
        easel.change(merging: "type-\(editing.id)") { items in
            guard let index = items.firstIndex(where: { $0.id == editing.id }) else { return }
            items[index].text = text
            items[index].fitText()
        }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        window?.makeFirstResponder(self)
        return true
    }

    func textDidEndEditing(_ notification: Notification) { endEditing() }

    /// closes the text field; an item left empty goes, and one changed to hold only an address becomes its link card
    func endEditing() {
        guard let editing else { return }
        self.editing = nil
        // the box's typing undoes on the window's stack only while it is open
        if let storage = editing.field.textStorage { editing.field.undoManager?.removeAllActions(withTarget: storage) }
        editing.field.delegate = nil
        editing.field.removeFromSuperview()
        easel.endStep()
        let text = editing.field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            easel.change(merging: "type-\(editing.id)") { $0.removeAll { $0.id == editing.id } }
            easel.endStep()
        } else if editing.field.string != editing.was, let url = Self.address(text) {
            easel.change { items in
                guard let index = items.firstIndex(where: { $0.id == editing.id }) else { return }
                var card = Self.fitted(.link(url, title: nil, at: items[index].frame.origin))
                card.id = editing.id
                items[index] = card
            }
        }
        needsDisplay = true
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: deleteSelection()
        case 126 where event.modifierFlags.contains(.command):
            origin.y = (content?.minY ?? 0) - Self.margin
            clampOrigin()
        case 125 where event.modifierFlags.contains(.command):
            origin.y = (content?.maxY ?? 0) + Self.margin - bounds.height / zoom
            clampOrigin()
        case 123: nudge(-step, 0)
        case 124: nudge(step, 0)
        case 125: nudge(0, step)
        case 126: nudge(0, -step)
        case 53:
            if playing != nil { stopPlaying() } else if selection.isEmpty { tool = .select } else { selection = [] }
        case 36, 76: if let first = easel.items.first(where: { selection.contains($0.id) }) { open(first) }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v" where event.modifierFlags.isDisjoint(with: [.command, .control, .option]): tool = .select
            case "t" where event.modifierFlags.isDisjoint(with: [.command, .control, .option]): tool = .text
            case let key? where event.modifierFlags.isDisjoint(with: [.command, .control, .option]) && Self.drawKeys[key] != nil: tool = .draw(Self.drawKeys[key]!)
            default: super.keyDown(with: event)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if (123...126).contains(event.keyCode) { easel.endStep() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "a"): selectEverything()
        case (.command, "c") where !selection.isEmpty: copyItems()
        case (.command, "x") where !selection.isEmpty: cut()
        case (.command, "v"): paste()
        case (.command, "d") where !selection.isEmpty: duplicate()
        case ([.command, .shift], "f") where !selection.isEmpty: restack(front: true)
        case ([.command, .shift], "b") where !selection.isEmpty: restack(front: false)
        case (.command, "0"): setZoom(1)
        case (.command, "="), (.command, "+"), ([.command, .shift], "+"), ([.command, .shift], "="): setZoom(zoom * 1.25)
        case (.command, "-"): setZoom(zoom / 1.25)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

/// a right- or control-click while typing opens the box's menu on the canvas; cut, copy and paste use the
/// canvas's pasteboard
private final class EaselField: NSTextView {
    private var board: NSPasteboard { (superview as? EaselCanvas)?.pasteboard ?? .general }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
    override func copy(_ sender: Any?) { _ = writeSelection(to: board, types: [.string]) }
    override func paste(_ sender: Any?) { _ = readSelection(from: board) }

    override func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(paste(_:)) else { return super.validateMenuItem(menuItem) }
        return isEditable && board.string(forType: .string) != nil
    }
}
