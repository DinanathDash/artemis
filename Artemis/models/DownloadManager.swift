// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import os
import WebKit

/// a single in-flight or completed download
@Observable
final class DownloadItem: NSObject, Identifiable {
    enum State {
        case downloading, finished, failed, cancelled
    }

    let id = UUID()
    private(set) var filename = "Download"
    private(set) var state: State = .downloading {
        didSet { if state != .downloading { letGo() } }
    }
    private(set) var fractionCompleted: Double = 0
    private(set) var bytesReceived: Int64 = 0
    /// expected total size when known; nil for chunked/unsized responses
    private(set) var totalBytes: Int64?
    private(set) var bytesPerSecond: Double?
    private(set) var secondsRemaining: TimeInterval?
    private(set) var destination: URL?
    private(set) var errorText: String?

    /// from an incognito window: shown as "Private download", never by name
    let isPrivate: Bool
    /// never started: the site's Downloads setting is Block
    let isBlocked: Bool

    @ObservationIgnored private var download: WKDownload?
    /// an agent's download, saved here without a panel
    @ObservationIgnored let agentFolder: URL?
    /// the page that started it, known after the download has ended too
    @ObservationIgnored private weak var source: WKWebView?
    func isFrom(_ webView: WKWebView) -> Bool { source === webView }
    @ObservationIgnored private var progressObservation: NSKeyValueObservation?
    @ObservationIgnored private var bytesObservation: NSKeyValueObservation?
    @ObservationIgnored private var totalObservation: NSKeyValueObservation?
    @ObservationIgnored private let sampleLock = NSLock()
    @ObservationIgnored private var rateSample = RateSample()
    /// the name the requester chose, over the one the response suggests
    @ObservationIgnored private let preferredFilename: String?
    /// where WebKit writes until the download finishes: `name.tag.download`, so Finder,
    /// Spotlight and launchers never offer a half-written file under its real name
    @ObservationIgnored private var partial: URL? {
        didSet { if let oldValue, partial == nil { stopTracking(oldValue) } }
    }
    @ObservationIgnored private var fileObservation: NSKeyValueObservation?
    /// `destination` came from a save panel, which has already confirmed replacing a file there
    @ObservationIgnored private var replacesDestination = false

    private struct RateSample {
        let startTime = CFAbsoluteTimeGetCurrent()
        var lastRateTime = CFAbsoluteTimeGetCurrent()
        var lastRateBytes: Int64 = 0
        var emaRate: Double?
        var lastPublishTime: CFAbsoluteTime = 0
        var lastPublishedBytes: Int64 = -1
        var lastPublishedTotal: Int64?
        var lastPublishedFraction = -1.0
        var isStopped = false
        var publishPending = false
        var pendingFraction: Double = 0
        var pendingBytes: Int64 = 0
        var pendingTotal: Int64?
        var pendingSpeed: Double?
        var pendingETA: TimeInterval?
    }

    init(download: WKDownload, filename: String? = nil, into agentFolder: URL? = nil, isPrivate: Bool) {
        self.download = download
        source = download.webView
        preferredFilename = filename
        self.agentFolder = agentFolder
        self.isPrivate = isPrivate
        isBlocked = false
        super.init()
        download.delegate = self
        progressObservation = download.progress.observe(
            \.fractionCompleted, options: [.initial, .new]
        ) { [weak self] progress, _ in
            self?.sampleProgress(progress)
        }
        bytesObservation = download.progress.observe(
            \.completedUnitCount, options: [.initial, .new]
        ) { [weak self] progress, _ in
            self?.sampleProgress(progress)
        }
        totalObservation = download.progress.observe(
            \.totalUnitCount, options: [.initial, .new]
        ) { [weak self] progress, _ in
            self?.sampleProgress(progress)
        }
    }

    deinit {
        progressObservation?.invalidate()
        bytesObservation?.invalidate()
        totalObservation?.invalidate()
    }

    private func letGo() {
        stopObserving()
        download = nil
    }

    #if ARTEMIS_LAB
        var holdsDownload: Bool {
            download != nil || progressObservation != nil || bytesObservation != nil || totalObservation != nil
        }
    #endif

    private func stopObserving() {
        sampleLock.lock()
        rateSample.isStopped = true
        rateSample.publishPending = false
        sampleLock.unlock()
        progressObservation?.invalidate()
        progressObservation = nil
        bytesObservation?.invalidate()
        bytesObservation = nil
        totalObservation?.invalidate()
        totalObservation = nil
    }

    nonisolated private func sampleProgress(_ progress: Progress) {
        let now = CFAbsoluteTimeGetCurrent()
        let fraction = progress.fractionCompleted
        let received = max(0, progress.completedUnitCount)
        let total: Int64? = progress.totalUnitCount > 0 ? progress.totalUnitCount : nil
        let throughput = progress.throughput.map(Double.init)
        let progressETA = progress.estimatedTimeRemaining

        sampleLock.lock()
        guard !rateSample.isStopped else {
            sampleLock.unlock()
            return
        }
        let dt = now - rateSample.lastRateTime
        if dt >= 0.5 {
            let delta = max(0, received - rateSample.lastRateBytes)
            let instant = Double(delta) / dt
            rateSample.emaRate = rateSample.emaRate.map { $0 * 0.65 + instant * 0.35 } ?? instant
            rateSample.lastRateTime = now
            rateSample.lastRateBytes = received
        }
        let speed = rateSample.emaRate ?? (
            (now - rateSample.startTime >= 0.25 && received > 0)
                ? Double(received) / (now - rateSample.startTime)
                : throughput
        )
        let eta: TimeInterval? =
            if let total, total > received, let speed, speed >= 1 {
                Double(total - received) / speed
            } else if let progressETA, progressETA > 0 {
                progressETA
            } else {
                nil
            }
        let fractionChanged =
            abs(fraction - rateSample.lastPublishedFraction) >= 0.01
            || (fraction >= 1 && rateSample.lastPublishedFraction < 1)
        let detailsChanged =
            total != rateSample.lastPublishedTotal
            || (total.map { received >= $0 } ?? false)
            || (rateSample.lastPublishedBytes <= 0 && received > 0)
            || (now - rateSample.lastPublishTime >= 0.5)
            || (received - rateSample.lastPublishedBytes >= (1 << 18) && now - rateSample.lastPublishTime >= 0.15)
        var shouldSchedule = false
        if fractionChanged || detailsChanged {
            if detailsChanged {
                rateSample.lastPublishTime = now
                rateSample.lastPublishedBytes = received
                rateSample.lastPublishedTotal = total
            }
            if fractionChanged {
                rateSample.lastPublishedFraction = fraction
            }
            rateSample.pendingFraction = fraction
            rateSample.pendingBytes = received
            rateSample.pendingTotal = total
            rateSample.pendingSpeed = speed
            rateSample.pendingETA = eta
            if !rateSample.publishPending {
                rateSample.publishPending = true
                shouldSchedule = true
            }
        }
        sampleLock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            self?.flushProgress()
        }
    }

    private func flushProgress() {
        sampleLock.lock()
        let stopped = rateSample.isStopped
        let fraction = rateSample.pendingFraction
        let received = rateSample.pendingBytes
        let total = rateSample.pendingTotal
        let speed = rateSample.pendingSpeed
        let eta = rateSample.pendingETA
        rateSample.publishPending = false
        sampleLock.unlock()

        guard !stopped, state == .downloading else { return }
        if fractionCompleted != fraction { fractionCompleted = fraction }
        if bytesReceived != received { bytesReceived = received }
        if totalBytes != total { totalBytes = total }
        if bytesPerSecond != speed { bytesPerSecond = speed }
        if secondsRemaining != eta { secondsRemaining = eta }
    }

    private static let fileByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func formatBytes(_ count: Int64) -> String {
        fileByteFormatter.string(fromByteCount: count)
    }

    private static var iconCache: [String: NSImage] = [:]

    static func fileIcon(for filename: String) -> NSImage {
        let ext = (filename as NSString).pathExtension.lowercased()
        if let cached = iconCache[ext] { return cached }
        let type = UTType(filenameExtension: ext) ?? .data
        let image = NSWorkspace.shared.icon(for: type)
        if iconCache.count >= 64 { iconCache.removeAll(keepingCapacity: true) }
        iconCache[ext] = image
        return image
    }

    private static let remainingFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.zeroFormattingBehavior = .dropLeading
        return formatter
    }()

    static func formatRemaining(_ seconds: TimeInterval) -> String {
        let clamped = max(1, Int(seconds.rounded()))
        return remainingFormatter.string(from: TimeInterval(clamped)) ?? "\(clamped)s"
    }

    /// how far it has got: a percentage, or the bytes so far while the size is unknown
    var progressText: String {
        totalBytes == nil && bytesReceived > 0 ? Self.formatBytes(bytesReceived) : "\(Int(fractionCompleted * 100))%"
    }

    /// safari-style progress line: received of total, speed, and remaining time
    var detailText: String {
        switch state {
        case .downloading:
            var parts: [String] = []
            if let totalBytes {
                parts.append("\(Self.formatBytes(bytesReceived)) of \(Self.formatBytes(totalBytes))")
            } else if bytesReceived > 0 {
                parts.append(Self.formatBytes(bytesReceived))
            }
            if let bytesPerSecond, bytesPerSecond >= 1 {
                parts.append("\(Self.formatBytes(Int64(bytesPerSecond)))/s")
            }
            if let secondsRemaining, secondsRemaining >= 1 {
                parts.append("\(Self.formatRemaining(secondsRemaining)) left")
            }
            return parts.isEmpty ? "Starting…" : parts.joined(separator: " · ")
        case .finished:
            let finalSize = totalBytes ?? (bytesReceived > 0 ? bytesReceived : nil)
            return finalSize.map(Self.formatBytes) ?? ""
        case .failed:
            return errorText ?? "Failed"
        case .cancelled:
            return ""
        }
    }

    init(blocked filename: String, isPrivate: Bool) {
        if !filename.isEmpty { self.filename = filename }
        preferredFilename = nil
        agentFolder = nil
        self.isPrivate = isPrivate
        isBlocked = true
        state = .failed
        super.init()
    }

    /// a file the app wrote itself, such as the PDF viewer's save, or failed to write with `error`
    init(saved file: URL, isPrivate: Bool, error: Error? = nil) {
        filename = file.lastPathComponent
        destination = error == nil ? file : nil
        state = error == nil ? .finished : .failed
        fractionCompleted = error == nil ? 1 : 0
        errorText = error?.localizedDescription
        preferredFilename = nil
        agentFolder = nil
        self.isPrivate = isPrivate
        isBlocked = false
        super.init()
    }

    func cancel() {
        let running = download
        state = .cancelled
        bytesPerSecond = nil
        secondsRemaining = nil
        running?.cancel()
        // the path stays known, so a finish WebKit already had in flight is deleted too
        if let partial {
            try? FileManager.default.removeItem(at: partial)
            stopTracking(partial)
        }
        DownloadManager.shared.changed(self)
    }

    func open() {
        guard state == .finished, let destination else { return }
        FileNotice.open(destination)
    }

    /// marks a finished download as a web download, as Safari does, so Gatekeeper
    /// checks an app inside it before it first runs. LaunchServices logs `source`
    /// in a database that outlives the file, so a private download passes none
    nonisolated static func quarantine(_ file: URL, from source: URL?) {
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Artemis",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let source { properties[kLSQuarantineDataURLKey as String] = source }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var file = file
        do { try file.setResourceValues(values) } catch { debugLog("download quarantine failed: \(error)") }
    }

    /// lists `partial` once bytes arrive, as WebKit makes the file only then
    private func track(_ partial: URL, of download: WKDownload) {
        fileObservation = download.progress.observe(\.completedUnitCount, options: .new) { [weak self] _, _ in
            guard let entry = UnfinishedDownloads.Entry(partial.path) else { return }
            DispatchQueue.main.async {
                guard let self, self.fileObservation != nil else { return }
                self.fileObservation = nil
                UnfinishedDownloads.add(entry)
            }
        }
    }

    private func stopTracking(_ partial: URL) {
        fileObservation = nil
        UnfinishedDownloads.forget(partial)
    }

    private func discardPartial() {
        if let partial { try? FileManager.default.removeItem(at: partial) }
        partial = nil
    }

    func revealInFinder() {
        guard let destination else { return }
        FileNotice.reveal(destination)
    }

    /// moves a finished `partial` to `destination`, over a file already there when `replacing`, else to a
    /// numbered sibling, since another download may have taken the name meanwhile
    static func place(_ partial: URL, at destination: URL, replacing: Bool) throws -> URL {
        guard replacing, FileManager.default.fileExists(atPath: destination.path) else {
            let target = uniqueURL(for: destination)
            try FileManager.default.moveItem(at: partial, to: target)
            return target
        }
        return try FileManager.default.replaceItemAt(destination, withItemAt: partial) ?? destination
    }

    /// moves `partial` into `folder` as `name` or a numbered sibling, never over or through anything already
    /// there, and never into a folder that became a link
    private static func place(_ partial: URL, into folder: URL, as name: String) throws -> URL {
        let directory = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for counter in 1...1000 {
            let candidate = counter == 1 ? name : ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            if renameatx_np(AT_FDCWD, partial.path, directory, candidate, UInt32(RENAME_EXCL)) == 0 {
                return folder.appendingPathComponent(candidate)
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw POSIXError(.EEXIST)
    }

    /// where `url`'s file waits until it is whole: beside it, under a name no other download is given and, when
    /// private, that says nothing of `url`'s
    static func partial(of url: URL, isPrivate: Bool) -> URL {
        let name = isPrivate ? "" : "\(url.lastPathComponent.prefix(200))."
        return url.deletingLastPathComponent().appendingPathComponent("\(name)\(UUID().uuidString.prefix(8)).download")
    }

    nonisolated static let agentPartials = AppStorageLocation.directory.appendingPathComponent("Agent downloads", isDirectory: true)

    /// `url`, or a numbered sibling of it: never one of `taken`, nor a name anything, even a dangling link, already has
    nonisolated static func uniqueURL(for url: URL, besides taken: Set<URL> = []) -> URL {
        var candidate = url
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while taken.contains(candidate) || (try? FileManager.default.attributesOfItem(atPath: candidate.path)) != nil {
            let name = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }
}

// MARK: - WKDownloadDelegate

extension DownloadItem: WKDownloadDelegate {
    /// a cancelled save panel cancels the download. must stay the completion-handler form: WebKit
    /// never calls the async one
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        #if ARTEMIS_LAB
            let began = ContinuousClock.now
            defer { Bench.span("download destination", since: began) }
        #endif
        if let agentFolder {
            let name = Self.plainName(preferredFilename ?? suggestedFilename)
            return start(at: Self.uniqueURL(for: agentFolder.appendingPathComponent(name)), download, completionHandler)
        }
        Self.chooseDestination(for: preferredFilename ?? suggestedFilename, in: download.webView?.window) {
            [weak self] url, picked in
            guard let self, state != .cancelled, let url else { return completionHandler(nil) }
            replacesDestination = picked
            start(at: url, download, completionHandler)
        }
    }

    /// one path component, shown as it is on one line: no separators, no bidi controls, which can show
    /// `gpj.command` as `dnammoc.jpg`, no line breaks pushing the extension off the label, no leading dot
    static func plainName(_ name: String) -> String {
        let shown = name.unicodeScalars.filter { isShown($0) }.map { $0 == "/" || $0 == ":" ? "_" : $0 }
        let plain = String(String.UnicodeScalarView(shown)).drop { $0 == "." }
        return plain.isEmpty ? "Download" : String(plain)
    }

    private static func isShown(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isBidiControl { return false }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
    }

    /// a non-clashing name in the chosen folder, or where a save panel says when asking each time or `asking`,
    /// `picked` then meaning the panel already confirmed replacing; nil when the panel is cancelled
    static func chooseDestination(
        for name: String, in window: NSWindow?, asking: Bool = false, _ chosen: @escaping (URL?, _ picked: Bool) -> Void
    ) {
        let name = plainName(name)
        // a test run's downloads never land in a folder the user picked
        let folder = AppStorageLocation.isTestRun ? DownloadManager.defaultFolder : DownloadManager.folder
        guard DownloadManager.asksEachTime || asking, !AppStorageLocation.isTestRun else {
            return chosen(uniqueURL(for: folder.appendingPathComponent(name)), false)
        }
        let panel = FilePanel.save()
        panel.directoryURL = folder
        panel.nameFieldStringValue = name
        let answered: (NSApplication.ModalResponse) -> Void = {
            let (url, picked) = Self.answer($0 == .OK ? panel.url : nil)
            chosen(url, picked)
        }
        // a sheet on the page's window can't open behind it or on another Space
        if let window, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: answered)
        } else {
            panel.begin(completionHandler: answered)
        }
    }

    /// a save panel's answer as `chosen` takes it. The panel asks about replacing only a file that is there
    /// as it answers, so only then is `picked` true
    static func answer(_ url: URL?) -> (url: URL?, picked: Bool) {
        (url, url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
    }

    private func start(at url: URL, _ download: WKDownload, _ completionHandler: @escaping (URL?) -> Void) {
        DownloadFlight.launch(filename: url.lastPathComponent, from: download.webView)

        filename = url.lastPathComponent
        destination = url
        // an agent's partial file sits where agents can't plant a link
        if agentFolder != nil {
            try? FileManager.default.createDirectory(at: Self.agentPartials, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let partial = agentFolder == nil
            ? Self.partial(of: url, isPrivate: isPrivate)
            : Self.agentPartials.appendingPathComponent("\(UUID().uuidString).download")
        self.partial = partial
        if agentFolder == nil, !isPrivate { track(partial, of: download) }
        debugLog("download destination chosen: \(url.path)")
        completionHandler(partial)
    }

    /// an agent's download follows a redirect only to another http or https address
    func download(
        _ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void
    ) {
        let web = ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "") && request.url?.host() != nil
        decisionHandler(agentFolder == nil || web ? .allow : .cancel)
    }

    func downloadDidFinish(_ download: WKDownload) {
        stopObserving()
        self.download = nil
        guard state != .cancelled else { return discardPartial() }
        if let partial, let destination {
            // before the move, so the file never has its real name unmarked
            Self.quarantine(partial, from: isPrivate ? nil : download.originalRequest?.url)
            do {
                let target = try agentFolder.map { try Self.place(partial, into: $0, as: destination.lastPathComponent) }
                    ?? Self.place(partial, at: destination, replacing: replacesDestination)
                self.destination = target
                filename = target.lastPathComponent
            } catch {
                // the whole file stays under its unfinished name
                self.partial = nil
                self.destination = nil
                return fail(error)
            }
            self.partial = nil
        }
        fractionCompleted = 1
        bytesPerSecond = nil
        secondsRemaining = nil
        if let total = totalBytes, bytesReceived < total { bytesReceived = total }
        else if totalBytes == nil, bytesReceived > 0 { totalBytes = bytesReceived }
        state = .finished
        DownloadManager.shared.changed(self)
        debugLog("download finished: \(filename)")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        debugLog("download FAILED: \(error as NSError) userInfo: \((error as NSError).userInfo)")
        stopObserving()
        self.download = nil
        discardPartial()
        guard state != .cancelled else { return }

        // a -999 we didn't ask for is WebKit dropping a duplicate of another download
        if (error as NSError).code == NSURLErrorCancelled {
            DownloadManager.shared.remove(self)
            return
        }

        fail(error)
    }

    private func fail(_ error: Error) {
        bytesPerSecond = nil
        secondsRemaining = nil
        state = .failed
        errorText = error.localizedDescription
        DownloadManager.shared.changed(self)
        // the description can name the file, so only the code is kept
        Diagnostics.record(
            area: "downloads",
            message: "download failed: \((error as NSError).domain) \((error as NSError).code)",
            level: .warning,
            inPrivate: isPrivate)
    }
}

/// owns all downloads for the app
@Observable
final class DownloadManager {
    static let shared = DownloadManager()
    /// a folder path the user picked; absent means `defaultFolder`
    static let folderKey = "downloadsFolder"
    static let asksEachTimeKey = "downloadsAskEachTime"

    /// ~/Downloads; a test run's sits in its data folder, as touching ~/Downloads can ask on the user's screen
    static let defaultFolder: URL = {
        guard AppStorageLocation.isTestRun else { return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
        let folder = AppStorageLocation.file("Downloads")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// the picked folder while it is a writable directory, else `defaultFolder`
    static var folder: URL {
        var isDirectory: ObjCBool = false
        guard let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty,
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
            FileManager.default.isWritableFile(atPath: path)
        else { return defaultFolder }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    static var asksEachTime: Bool { UserDefaults.standard.bool(forKey: asksEachTimeKey) }

    private(set) var items: [DownloadItem] = []

    var hasActiveDownloads: Bool {
        items.contains { $0.state == .downloading }
    }

    /// a download still running that this page started
    func isDownloading(from webView: WKWebView) -> Bool {
        items.contains { $0.state == .downloading && $0.isFrom(webView) }
    }

    /// what the sidebar's download pill shows: running and failed downloads, and
    /// finished ones for a few seconds
    private(set) var shelf: [DownloadItem] = []
    @ObservationIgnored private var dismissTasks: [UUID: Task<Void, Never>] = [:]

    /// the share of everything on the shelf still running, of known size, that has arrived
    var fraction: Double {
        let running = shelf.filter { $0.state == .downloading && $0.totalBytes != nil }
        guard !running.isEmpty else { return shelf.contains { $0.state == .downloading } ? 0 : 1 }
        return running.map(\.fractionCompleted).reduce(0, +) / Double(running.count)
    }

    /// the shelf's progress: the share arrived, or the bytes so far while no running download has a known size
    var progressText: String {
        let running = shelf.filter { $0.state == .downloading }
        guard !running.isEmpty, running.allSatisfy({ $0.totalBytes == nil && $0.bytesReceived > 0 }) else {
            return "\(Int(fraction * 100))%"
        }
        return DownloadItem.formatBytes(running.map(\.bytesReceived).reduce(0, +))
    }

    /// aggregate received/total, speed, and remaining time across running shelf items
    var detailText: String {
        let running = shelf.filter { $0.state == .downloading }
        guard !running.isEmpty else { return "" }
        let received = running.reduce(Int64(0)) { $0 + $1.bytesReceived }
        var parts: [String] = []
        if running.allSatisfy({ $0.totalBytes != nil }) {
            let total = running.compactMap(\.totalBytes).reduce(0, +)
            parts.append("\(DownloadItem.formatBytes(received)) of \(DownloadItem.formatBytes(total))")
        } else if received > 0 {
            parts.append(DownloadItem.formatBytes(received))
        }
        let speed = running.compactMap(\.bytesPerSecond).filter { $0 >= 1 }.reduce(0, +)
        if speed >= 1 { parts.append("\(DownloadItem.formatBytes(Int64(speed)))/s") }
        if let remaining = running.compactMap(\.secondsRemaining).filter({ $0 >= 1 }).max() {
            parts.append("\(DownloadItem.formatRemaining(remaining)) left")
        }
        return parts.isEmpty ? "Starting…" : parts.joined(separator: " · ")
    }

    func register(_ download: WKDownload, filename: String? = nil, into agentFolder: URL? = nil, isPrivate: Bool) {
        debugLog("download registered: \(download.originalRequest?.url?.absoluteString ?? "nil")")
        let item = DownloadItem(download: download, filename: filename, into: agentFolder, isPrivate: isPrivate)
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
        updateDock()
    }

    /// a file a page or an extension already holds, written where a download would go and put on the shelf;
    /// `view` is where it flies from. nil when the user cancels, false when the write fails
    @discardableResult
    func save(_ data: Data, as name: String, from source: URL?, isPrivate: Bool, in view: NSView?, asking: Bool = false) async -> Bool? {
        let (url, picked) = await withCheckedContinuation { chosen in
            DownloadItem.chooseDestination(for: name.isEmpty ? "Download" : name, in: view?.window, asking: asking) {
                chosen.resume(returning: ($0, $1))
            }
        }
        guard var url else { return nil }
        let source = isPrivate ? nil : source, partial = DownloadItem.partial(of: url, isPrivate: isPrivate)
        // off main: a network or iCloud volume can take seconds
        var error = await Task.detached { () -> Error? in
            do {
                try data.write(to: partial, options: .atomic)
                DownloadItem.quarantine(partial, from: source)
                return nil
            } catch { return error }
        }.value
        if error == nil {
            do { url = try DownloadItem.place(partial, at: url, replacing: picked) } catch let failed {
                error = failed
                try? FileManager.default.removeItem(at: partial)
            }
        }
        if error == nil { DownloadFlight.launch(filename: url.lastPathComponent, from: view) }
        let item = DownloadItem(saved: url, isPrivate: isPrivate, error: error)
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
        changed(item)
        return error == nil
    }

    /// at a quit: nothing picks a download up again, so none leaves its unfinished file
    func cancelRunning() {
        for item in items where item.state == .downloading { item.cancel() }
    }

    /// a download the site's Block setting stopped, shown on the shelf as blocked
    func refuse(_ filename: String, isPrivate: Bool) {
        let item = DownloadItem(blocked: filename, isPrivate: isPrivate)
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
    }

    /// everything but what's still running, from the Library and the sidebar's shelf
    func clearFinished() {
        for item in shelf where item.state != .downloading {
            dismissTasks.removeValue(forKey: item.id)?.cancel()
        }
        items.removeAll { $0.state != .downloading }
        shelf.removeAll { $0.state != .downloading }
    }

    func remove(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        dismiss(item)
    }

    func dismiss(_ item: DownloadItem) {
        dismissTasks.removeValue(forKey: item.id)?.cancel()
        shelf.removeAll { $0.id == item.id }
        updateDock()
    }

    /// a download finished, failed or was cancelled
    func changed(_ item: DownloadItem) {
        switch item.state {
        case .cancelled:
            dismiss(item)
        case .finished:
            updateDock()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            let id = item.id
            dismissTasks.removeValue(forKey: id)?.cancel()
            dismissTasks[id] = Task { [weak self, weak item] in
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.dismissTasks.removeValue(forKey: id)
                if let item { self.dismiss(item) }
            }
        case .failed, .downloading:
            dismissTasks.removeValue(forKey: item.id)?.cancel()
            updateDock()
        }
        forgetPrivate()
    }

    /// with no incognito window open, no private download that has ended stays listed; its file stays
    func forgetPrivate() {
        guard Diagnostics.privateWindows.withLock({ $0 }) == 0 else { return }
        for item in items where item.isPrivate && item.state != .downloading { remove(item) }
    }

    /// the Dock icon counts what's still arriving
    private func updateDock() {
        let running = shelf.filter { $0.state == .downloading }.count
        NSApp.dockTile.badgeLabel = running > 0 ? "\(running)" : nil
    }
}
