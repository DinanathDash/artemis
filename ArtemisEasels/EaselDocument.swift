// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import CryptoKit
import ImageIO

/// one thing on an easel; a `kind` this build doesn't know is kept and not drawn
nonisolated struct EaselItem: Codable, Identifiable, Equatable {
    nonisolated enum Kind: String {
        case text, image, link, ink, box, oval, line, arrow

        var isDrawn: Bool { ![.text, .image, .link].contains(self) }
    }

    nonisolated enum Ink: String, CaseIterable {
        case ink, red, orange, green, blue, purple

        var color: NSColor {
            switch self {
            case .ink: .labelColor
            case .red: .systemRed
            case .orange: .systemOrange
            case .green: .systemGreen
            case .blue: .systemBlue
            case .purple: .systemPurple
            }
        }
    }

    static let weights: [CGFloat] = [2, 4, 8]

    nonisolated enum TextSize: String, Codable, CaseIterable {
        case title, heading, body

        var font: NSFont {
            switch self {
            case .title: .systemFont(ofSize: 28, weight: .bold)
            case .heading: .systemFont(ofSize: 18, weight: .semibold)
            case .body: .systemFont(ofSize: 14)
            }
        }
    }

    var id = UUID()
    var kind: String
    /// in canvas points, y down
    var frame: CGRect
    var text: String?
    var size: TextSize?
    /// a file in the easel's `assets`
    var asset: String?
    var url: URL?
    var title: String?
    /// a drawn item's path, each point 0…1 across `frame`
    var points: [CGPoint]?
    var color: String?
    var weight: CGFloat?
    /// a box or oval filled with its colour at 75 %; absent is an outline
    var filled: Bool?
    /// set on an image taken from a page that refreshes
    var live: EaselLive?

    var known: Kind? { Kind(rawValue: kind) }

    /// as read from a file or another app: finite, its rects' origins within ±1,000,000 pt, its frame 1…100,000 pt a side
    /// (a live capture's rects 0…100,000) and its points within 10 frames of it
    var bounded: EaselItem {
        func bound(_ value: CGFloat, _ range: ClosedRange<CGFloat>, else fallback: CGFloat) -> CGFloat {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        func bound(_ rect: CGRect, least: CGFloat) -> CGRect {
            CGRect(
                x: bound(rect.minX, -1_000_000...1_000_000, else: 0), y: bound(rect.minY, -1_000_000...1_000_000, else: 0),
                width: bound(rect.width, least...100_000, else: least), height: bound(rect.height, least...100_000, else: least))
        }
        var item = self
        item.frame = bound(frame, least: 1)
        if let source = live?.source {
            item.live?.source.crop = bound(source.crop, least: 0)
            item.live?.source.fallback = bound(source.fallback, least: 0)
        }
        item.points = points?.map { CGPoint(x: bound($0.x, -10...10, else: 0), y: bound($0.y, -10...10, else: 0)) }
        item.weight = weight.map { bound($0, 0...100, else: EaselItem.weights[0]) }
        return item
    }

    static func text(_ text: String, size: TextSize = .body, at point: CGPoint, width: CGFloat = 260) -> EaselItem {
        var item = EaselItem(kind: Kind.text.rawValue, frame: CGRect(origin: point, size: CGSize(width: width, height: 0)), text: text, size: size)
        item.fitText()
        return item
    }

    static func link(_ url: URL, title: String?, at point: CGPoint) -> EaselItem {
        EaselItem(kind: Kind.link.rawValue, frame: CGRect(origin: point, size: CGSize(width: 280, height: 72)), url: url, title: title)
    }

    static func image(asset: String, size: CGSize, at point: CGPoint) -> EaselItem {
        let scale = min(1, 360 / max(size.width, size.height, 1))
        return EaselItem(
            kind: Kind.image.rawValue, frame: CGRect(origin: point, size: CGSize(width: size.width * scale, height: size.height * scale)), asset: asset)
    }

    /// a stroke or shape through `points`, in canvas points; a box or oval spans the first and last
    static func drawn(_ kind: Kind, through points: [CGPoint], color: Ink, weight: CGFloat) -> EaselItem? {
        guard let first = points.first else { return nil }
        var frame = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        frame.size = CGSize(width: max(frame.width, 1), height: max(frame.height, 1))
        return EaselItem(
            kind: kind.rawValue, frame: frame,
            points: points.map { CGPoint(x: ($0.x - frame.minX) / frame.width, y: ($0.y - frame.minY) / frame.height) }, color: color.rawValue, weight: weight)
    }

    /// a drawn item is hit within `slop` of its stroke, or anywhere inside when filled; anything else anywhere in its frame
    func contains(_ point: CGPoint, slop: CGFloat) -> Bool {
        guard points != nil else { return frame.contains(point) }
        if filled == true, path.contains(point) { return true }
        return path.cgPath.copy(strokingWithWidth: (weight ?? 2) + 2 * slop, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(point)
    }

    /// a drawn item's outline in canvas points
    var path: NSBezierPath {
        let path = NSBezierPath(), at = (points ?? []).map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
        path.lineWidth = weight ?? 2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch known {
        case .box: path.appendRoundedRect(frame, xRadius: 4, yRadius: 4)
        case .oval: path.appendOval(in: frame)
        default:
            guard let first = at.first, let last = at.last else { return path }
            path.move(to: first)
            for point in at.dropFirst() { path.line(to: point) }
            if at.count == 1 { path.line(to: first) }
            guard known == .arrow, at.count > 1 else { return path }
            let angle = atan2(last.y - at[at.count - 2].y, last.x - at[at.count - 2].x), reach = path.lineWidth * 3 + 6
            for side in [-1.0, 1.0] {
                path.move(to: last)
                path.line(to: CGPoint(x: last.x - reach * cos(angle + side * 0.5), y: last.y - reach * sin(angle + side * 0.5)))
            }
        }
        return path
    }

    var attributed: NSAttributedString {
        NSAttributedString(string: text ?? "", attributes: [.font: (size ?? .body).font, .foregroundColor: NSColor.labelColor])
    }

    /// a text item is as tall as its text at its width
    mutating func fitText() {
        guard known == .text else { return }
        let bounds = attributed.boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        frame.size.height = max(ceil(bounds.height), ceil((size ?? .body).font.boundingRectForFont.height))
    }
}

/// `easel.json`; a file whose `version` is above this build's is left alone
nonisolated struct EaselFile: Codable {
    static let version = 1

    var version = EaselFile.version
    var name: String
    var items: [EaselItem] = []
    /// the Arc easel this was imported from: its id, else its file's hash
    var arc: String?

    init(name: String) { self.name = name }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        name = try values.decode(String.self, forKey: .name)
        items = try (values.decodeIfPresent([EaselItem].self, forKey: .items) ?? []).map(\.bounded)
        arc = try values.decodeIfPresent(String.self, forKey: .arc)
    }
}

/// one open easel, shared by every canvas on it
final class EaselDocument {
    nonisolated static let maxItems = 500
    /// the longest side a stored picture keeps, in pixels
    nonisolated static let maxSide = 4096
    /// a still picture over this many bytes, and over 8 a pixel, is encoded again
    private nonisolated static let maxPlainBytes = 4 << 20
    private static var open: [URL: EaselDocument] = [:]

    let id: String
    private let folder: URL
    private(set) var file: EaselFile
    private var isDirty = false
    private var saving: DispatchWorkItem?
    private var forgotten = false
    private var undone: [[EaselItem]] = [], redone: [[EaselItem]] = []
    /// when each step in `undone` and `redone` was made or last moved across, in system uptime
    fileprivate var undoneAt: [TimeInterval] = [], redoneAt: [TimeInterval] = []
    private(set) lazy var steps = EaselSteps(self)
    private var merging: String?
    private var refreshing: Task<Void, Never>?
    /// a full refresh waiting behind the running one; more asks join it
    private var queued: (canvas: ObjectIdentifier, task: Task<Void, Never>)?
    /// last refresh attempt per live item this session, so a failing page waits a full interval
    private var attempted: [UUID: Date] = [:]
    /// called after every change, keyed by canvas
    var watchers: [ObjectIdentifier: () -> Void] = [:]

    init(id: String, folder: URL, file: EaselFile) {
        self.id = id
        self.folder = folder
        self.file = file
    }

    var items: [EaselItem] { file.items }
    var canUndo: Bool { !undone.isEmpty }
    var canRedo: Bool { !redone.isEmpty }
    private var directory: URL { Self.directory(id, in: folder) }
    var assets: URL { directory.appendingPathComponent("assets", isDirectory: true) }

    private static func directory(_ id: String, in folder: URL) -> URL { folder.appendingPathComponent(id, isDirectory: true) }

    private static func read(_ id: String, in folder: URL) -> EaselFile? {
        guard let data = try? Data(contentsOf: directory(id, in: folder).appendingPathComponent("easel.json")),
            let file = try? JSONDecoder().decode(EaselFile.self, from: data), file.version <= EaselFile.version
        else { return nil }
        return file
    }

    static func info(_ id: String, in folder: URL) -> EaselInfo? {
        let at = directory(id, in: folder)
        if let live = open[at] { return EaselInfo(id: id, name: live.file.name, edited: edited(at)) }
        return read(id, in: folder).map { EaselInfo(id: id, name: $0.name, edited: edited(at)) }
    }

    static func open(_ id: String, in folder: URL) -> EaselDocument? {
        let at = directory(id, in: folder)
        if let live = open[at] { return live }
        guard let file = read(id, in: folder) else { return nil }
        let easel = EaselDocument(id: id, folder: folder, file: file)
        open[at] = easel
        return easel
    }

    /// the open copy of `id` is dropped and never saves again
    static func forget(_ id: String, in folder: URL) {
        guard let easel = open.removeValue(forKey: directory(id, in: folder)) else { return }
        easel.saving?.cancel()
        easel.forgotten = true
    }

    static func flushAll() {
        for easel in open.values where easel.isDirty { easel.save() }
    }

    private static func edited(_ directory: URL) -> Date {
        let file = directory.appendingPathComponent("easel.json")
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// one undo step per call; consecutive calls with the same `key` share a step until `endStep`
    func change(merging key: String? = nil, _ edit: (inout [EaselItem]) -> Void) {
        let before = file.items
        edit(&file.items)
        if file.items.count > Self.maxItems { file.items = before }
        guard file.items != before else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if key == nil || key != merging {
            undone.append(before)
            undoneAt.append(now)
            if undone.count > 200 {
                undone.removeFirst()
                undoneAt.removeFirst()
            }
        } else if !undoneAt.isEmpty {
            undoneAt[undoneAt.count - 1] = now
        }
        merging = key
        redone = []
        redoneAt = []
        touch()
    }

    func endStep() { merging = nil }

    func undo() {
        guard let last = undone.popLast() else { return }
        undoneAt.removeLast()
        redone.append(file.items)
        redoneAt.append(ProcessInfo.processInfo.systemUptime)
        file.items = last
        merging = nil
        touch()
    }

    func redo() {
        guard let next = redone.popLast() else { return }
        redoneAt.removeLast()
        undone.append(file.items)
        undoneAt.append(ProcessInfo.processInfo.systemUptime)
        file.items = next
        merging = nil
        touch()
    }

    /// changes an item outside undo; the steps holding it take the same picture and refresh state
    func refreshed(_ id: UUID, _ edit: (inout EaselItem) -> Void) {
        guard let index = file.items.firstIndex(where: { $0.id == id }) else { return }
        let old = file.items[index].asset
        edit(&file.items[index])
        let item = file.items[index], aspect = item.frame.height / max(item.frame.width, 1)
        func patch(_ steps: inout [[EaselItem]]) {
            for step in steps.indices {
                for at in steps[step].indices where steps[step][at].id == id {
                    steps[step][at].asset = item.asset
                    steps[step][at].frame.size.height = steps[step][at].frame.width * aspect
                    if let live = item.live {
                        steps[step][at].live?.refreshed = live.refreshed
                        steps[step][at].live?.failure = live.failure
                    }
                }
            }
        }
        patch(&undone)
        patch(&redone)
        if let old, old != item.asset, !(file.items + undone.joined() + redone.joined()).contains(where: { $0.asset == old }),
            let gone = pictureFile(old)
        {
            try? FileManager.default.removeItem(at: gone)
        }
        touch()
    }

    /// takes the first `maxLive` live pictures again one at a time, or only `only`; stops when `canvas` leaves
    /// its window or the host says to wait
    func refreshLive(from canvas: EaselCanvas, staleOnly: Bool, only: UUID? = nil) async {
        if staleOnly, let refreshing { return await refreshing.value }
        if !staleOnly, only == nil, let queued, queued.canvas == ObjectIdentifier(canvas) { return await queued.task.value }
        let before = refreshing
        let run = Task {
            await before?.value
            if !staleOnly, only == nil, queued?.canvas == ObjectIdentifier(canvas) { queued = nil }
            for id in items.filter({ $0.live != nil }).prefix(Self.maxLive).map(\.id) where only == nil || only == id {
                guard canvas.window != nil, !forgotten else { return }
                let now = Date()
                guard let item = items.first(where: { $0.id == id }), let live = item.live, let url = item.url,
                    !staleOnly || (live.isStale(now) && (attempted[id].map { now.timeIntervalSince($0) >= live.every } ?? true))
                else { continue }
                let shot = await Easels.host.easels.snapshot(live.source, at: url, for: canvas)
                if case .waiting = shot { return }
                attempted[id] = now
                guard case .picture(let data) = shot else {
                    refreshed(id) { $0.live?.failure = shot == .signIn ? .signIn : .failed }
                    continue
                }
                let assets = assets
                let stored = await Task.detached { EaselDocument.store(data, in: assets) }.value
                refreshed(id) { item in
                    guard item.live != nil else { return }
                    guard let stored else {
                        item.live?.failure = .failed
                        return
                    }
                    item.asset = stored.asset
                    item.frame.size.height = item.frame.width * stored.size.height / max(stored.size.width, 1)
                    item.live?.refreshed = Date()
                    item.live?.failure = nil
                }
            }
        }
        refreshing = run
        if before != nil, !staleOnly, only == nil { queued = (ObjectIdentifier(canvas), run) }
        await run.value
        if refreshing == run { refreshing = nil }
    }

    func rename(_ name: String) {
        guard name != file.name, !name.isEmpty else { return }
        file.name = name
        touch()
        Easels.host.easels.renamed(id, to: name)
    }

    private func touch() {
        isDirty = true
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        for watcher in watchers.values { watcher() }
        NotificationCenter.default.post(name: .NSUndoManagerDidCloseUndoGroup, object: steps)
    }

    @discardableResult func save() -> Bool {
        saving?.cancel()
        guard !forgotten, (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil,
            let data = try? JSONEncoder().encode(file),
            (try? data.write(to: directory.appendingPathComponent("easel.json"), options: .atomic)) != nil
        else { return false }
        isDirty = false
        return true
    }

    // MARK: - Pictures

    /// stores a picture upright, scaled to `maxSide`, under its hash; the asset's name and its size in points.
    /// nil once the easel's own folder is gone
    nonisolated static func store(_ data: Data, in assets: URL) -> (asset: String, size: CGSize)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let kept = ["public.png": "png", "public.jpeg": "jpg", "com.compuserve.gif": "gif", "public.heic": "heic", "org.webmproject.webp": "webp"]
        var bytes = data, size = CGSize(width: width, height: height)
        var ext = (CGImageSourceGetType(source) as String?).flatMap { kept[$0] }
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) != 1
        let padded = CGImageSourceGetCount(source) <= 1 && CGFloat(data.count) > max(CGFloat(maxPlainBytes), 8 * width * height)
        if ext == nil || turned || padded || max(width, height) > CGFloat(maxSide) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                let png = NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
            else { return nil }
            (bytes, ext, size) = (png, "png", CGSize(width: scaled.width, height: scaled.height))
        }
        let name = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() + "." + ext!
        let file = assets.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.fileExists(atPath: assets.path) || (try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)) != nil,
                (try? bytes.write(to: file, options: .atomic)) != nil
            else { return nil }
        }
        return (name, size)
    }

    /// an asset is a bare file name, never a path out of the folder
    func pictureFile(_ asset: String) -> URL? {
        asset == (asset as NSString).lastPathComponent ? assets.appendingPathComponent(asset) : nil
    }
}

/// an easel's steps as an undo stack, for the window's Undo and Redo
final class EaselSteps: UndoManager, TimedSteps {
    private unowned let easel: EaselDocument

    init(_ easel: EaselDocument) {
        self.easel = easel
        super.init()
    }

    override var canUndo: Bool { easel.canUndo }
    override var canRedo: Bool { easel.canRedo }
    override func undo() { easel.undo() }
    override func redo() { easel.redo() }
    var undoAt: TimeInterval? { easel.undoneAt.last }
    var redoAt: TimeInterval? { easel.redoneAt.last }
}
