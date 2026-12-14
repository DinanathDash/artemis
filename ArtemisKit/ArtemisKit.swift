// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// raised when the kit gains API; the app skips a plug-in built against a higher one
public let artemisKitAPI = 6

/// a plug-in's main class, returned by its `@_cdecl("artemisAddon") public func … -> AnyClass`. the app
/// makes one when the add-on is added or at launch, and calls `stop` when it is removed
@MainActor open class ArtemisAddon: NSObject {
    public required override init() { super.init() }

    open func start(_ host: AddonHost) {}

    open func stop() {}

    /// true keeps the page's web view awake (never hibernated)
    open func holds(_ page: WKWebView) -> Bool { false }

    /// the page just went behind a space lock: close anything showing its content
    open func locked(_ page: WKWebView) {}
}

@MainActor public protocol AddonHost: AnyObject {
    /// a command on the focused page, in the View menu and ⌘T; dropped when the add-on is removed
    func add(_ command: PageCommand)
    var design: AddonDesign { get }
    var capture: CaptureHost { get }
    var intelligence: IntelligenceHost { get }
    var easels: EaselHost { get }
}

/// the app's own controls, drawn for a plug-in. a later requirement comes with a default in an extension, so
/// plug-ins built before it keep loading
@MainActor public protocol AddonDesign: AnyObject {
    func tooltip(_ view: AnyView, _ text: String) -> AnyView
    /// `keys` are the control's shortcut as keycaps, e.g. ["⌘", "S"]
    func tooltip(_ view: AnyView, _ text: String, keys: [String]) -> AnyView
    /// the glass segmented control; nil `width` sizes it to its segments
    func segments(_ title: String, selection: Binding<Int>, labels: [String], width: CGFloat?) -> AnyView
    func infoButton(_ text: String) -> AnyView
    func colorSwatch(_ color: Binding<Color>) -> AnyView
    /// the window's close, minimise and zoom buttons, laid out as the browser's are
    func trafficLights() -> AnyView
    var trafficLightsSize: CGSize { get }
    /// behind a bar, it drags the window and zooms it on a double click
    func dragStrip() -> AnyView
    /// a plain Settings row, title then `control`, that Settings search reveals as `setting`
    func settingsRow(_ title: String, info: String, setting: String, control: AnyView) -> AnyView
}

extension AddonDesign {
    public func tooltip(_ view: AnyView, _ text: String, keys: [String]) -> AnyView { tooltip(view, text) }
}

@MainActor public struct PageCommand {
    public struct Key {
        public let key: Character
        public let modifiers: NSEvent.ModifierFlags

        public init(_ key: Character, _ modifiers: NSEvent.ModifierFlags = []) {
            self.key = key
            self.modifiers = modifiers
        }
    }

    public let id: String
    public let symbol: String
    public let keywords: [String]
    /// the first is shown in the menu; the rest are extra shortcuts
    public let keys: [Key]
    /// nil while the page has no web view yet
    public let title: (WKWebView?) -> String
    public let run: (WKWebView) -> Void

    public init(
        id: String, symbol: String, keywords: [String] = [], keys: [Key] = [],
        title: @escaping (WKWebView?) -> String, run: @escaping (WKWebView) -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.keywords = keywords
        self.keys = keys
        self.title = title
        self.run = run
    }
}

/// the web-apps add-on's half: each web app's launcher in Applications, a small native app holding its Dock tile,
/// badge and ⌘-Tab entry that hands every activation to this browser. a launcher is named by the app's `id`
@MainActor public protocol WebAppLaunchers: AnyObject {
    /// writes or rewrites the launcher at `bundle`; it keeps the `ArtemisAppID` Info.plist key the browser reads
    func write(_ bundle: URL, id: UUID, name: String, icon: NSImage)
    /// false for one an older build wrote, which `write` brings up to date
    func isCurrent(_ bundle: URL) -> Bool
    func icon(of bundle: URL) -> NSImage?
    func launch(_ bundle: URL)
    func quit(_ id: UUID)
    func isRunning(_ id: UUID) -> Bool
    /// nil or empty clears it
    func badge(_ id: UUID, _ label: String?)
    func iconChanged(_ id: UUID)
    /// told of a launcher quit from the Dock or with ⌘Q
    var quitFromDock: ((UUID) -> Void)? { get set }
}

/// what a capture takes of a page
public enum CaptureArea: Equatable, Sendable {
    /// in the web view's points, top-left origin; may reach past the viewport
    case rect(CGRect)
    case visible
    case fullPage
}

/// what the capture add-on asks of the app
@MainActor public protocol CaptureHost: AnyObject {
    func image(_ area: CaptureArea, of page: WKWebView) async -> CGImage?
    /// the element under `point`, widened `levels` ancestors up, in the web view's points
    func elementRect(at point: CGPoint, levels: Int, of page: WKWebView) async -> CGRect?
    func isPrivate(_ page: WKWebView) -> Bool
    func title(of page: WKWebView) -> String
    var capturesFolder: URL { get }
    var downloadsFolder: URL { get }
    /// an unused PNG path in `directory` named after `title`
    func freshFile(named title: String, in directory: URL) -> URL
    /// how many lines `secrets` judges at most
    var secretsAsked: Int { get }
    /// whether each (text, line) holds a secret, by the on-device model; nil when it can't be asked
    func secrets(among lines: [(String, String)]) async -> [Bool]?
}

/// the capture add-on's half: the picker over a page, the editor, and its presets
@MainActor public protocol CaptureService: AnyObject {
    /// puts the picker over `page`; a second call while one is up dismisses it
    func pick(on page: WKWebView)
    func take(_ area: CaptureArea, of page: WKWebView) async
    /// saves every open editor's work on the calling thread, for a quit
    func flushAll()
    /// opens a capture on disk in the editor; `isScreenshot` marks one macOS took
    func show(_ file: URL, source: URL?, isScreenshot: Bool)
    /// the Presets rows of the add-on's settings page
    func presetRows() -> AnyView
    /// the presets stored under `CaptureKeys.presets`, as id and name
    func presets(in stored: Data?) -> [(id: String, name: String)]
}

/// the defaults keys the capture settings and the add-on both read
public enum CaptureKeys {
    public static let presets = "capturePresets"
    public static let standingPreset = "capturePresetDefault"
    public static let warns = "captureWarnsSensitive"
    public static let asksToDelete = "captureAsksBeforeDelete"
    public static let rulerZooms = "captureRulerZooms"
    public static let exportCompact = "captureExportCompact"
    public static let showsScreenshots = "capturesShowScreenshots"
}

/// the capture add-on's own self-tests, in a lab build; the app's harness runs a group by name
@MainActor public protocol CaptureSelfTests: AnyObject {
    func selfTest(_ group: String, in lab: CaptureLab) async
    /// stages the editor's store pictures over `page`: `shot` images a screen rect under a name, a popover's own image goes in `folder`
    func stageShots(of page: WKWebView, in frame: CGRect, folder: URL, lab: CaptureLab, shot: @escaping @MainActor (String, Bool, CGRect) async -> Void) async
    var pasteboard: NSPasteboard { get set }
    /// the newest open editor
    var editor: (window: NSWindow, canvas: NSView, marks: Int)? { get }
}

/// what those tests ask of the app around them
@MainActor public protocol CaptureLab: AnyObject {
    func record(_ name: String, _ ok: Bool, _ detail: String)
    func note(_ text: String)
    /// a new blank tab's page
    func page(selected: Bool) -> WKWebView
    /// the page of a new incognito window, which `close` shuts
    func privatePage() -> WKWebView?
    func close(_ page: WKWebView)
    func load(_ page: WKWebView, html: String, at base: String) async
    /// puts the pages side by side; the result undoes it
    func split(_ pages: [WKWebView]) -> () -> Void
    var pixelCap: CGFloat { get }
    /// the Library's captures as it lists them
    func captures() async -> [(url: URL, source: URL?, isScreenshot: Bool)]
    var screenshotsFolder: URL? { get set }
    /// opens the Library's Captures list in the sidebar; the result puts the sidebar back
    func showCaptures() -> () -> Void
    /// lights a Settings row as search does; nil clears it
    func reveal(_ setting: String?)
}

/// the defaults keys the intelligence settings and the add-on both read: one switch per feature
public enum IntelligenceKeys {
    public static let tidyTitles = "intelligenceTidyTitles"
    public static let askPage = "intelligenceAskPage"
    public static let iconIdeas = "intelligenceIconIdeas"
    public static let settingsSearch = "intelligenceSettingsSearch"
    public static let routingRules = "intelligenceRoutingRules"
    public static let captureSecrets = "intelligenceCaptureSecrets"
    public static let askHistory = "intelligenceAskHistory"
    public static let sortTabs = "intelligenceSortTabs"
    public static let all = [tidyTitles, askPage, iconIdeas, settingsSearch, routingRules, captureSecrets, askHistory, sortTabs]
    /// where a feature's choice of engine is stored, as the engine's id
    public static func engine(_ key: String) -> String { key + "Engine" }
}

/// what the intelligence add-on asks of the app
public protocol IntelligenceHost: AnyObject, Sendable {
    func log(_ line: String)
    var keychainOwner: String { get }
    func secret(_ service: String, _ account: String) -> Data?
    func putSecret(_ service: String, _ account: String, _ secret: Data)
    func deleteSecret(_ service: String, _ account: String)
    /// whether a link rule's glob catches `url`
    func rule(_ pattern: String, matches url: URL) -> Bool
}

/// a link rule drafted from a sentence, with the urls offered for it and why it was rejected, if it was
public struct RouteDraft: Sendable {
    public var pattern: String
    public var spaceName: String
    public var examples: [String]
    public var counterExamples: [String]
    public var problem: String?
    public var revised: Bool

    public init(pattern: String, spaceName: String, examples: [String], counterExamples: [String], problem: String?, revised: Bool) {
        self.pattern = pattern
        self.spaceName = spaceName
        self.examples = examples
        self.counterExamples = counterExamples
        self.problem = problem
        self.revised = revised
    }
}

/// the intelligence add-on's half: each job on Apple's on-device model or a server the user added. every job
/// answers nil when its model is unavailable or fails
@MainActor public protocol IntelligenceService: AnyObject {
    /// whether Apple's on-device model can be used, and in words why not
    var isReady: Bool { get }
    var readinessNote: String { get }
    func refreshReadiness()
    /// switched on with a model to run it. a private tab's words never leave the Mac
    func canRun(_ key: String, inPrivate: Bool) -> Bool
    /// how many lines `secrets` takes at once
    var secretsAsked: Int { get }
    func asksForSummary(_ question: String) -> Bool
    func needsLiveData(_ question: String) -> Bool
    func looksLikeInjection(title: String, context: String?) -> Bool
    func titleCore(_ title: String) -> String
    func tidyTitle(pageTitle: String, host: String, context: String?, isFrontPage: Bool) async -> String?
    func answer(question: String, pageText: String, actions: [String]?) async -> String?
    func standalone(question: String, pageText: String?) async -> String
    /// what the model knows without the page; nil when unsure
    func recall(question: String) async -> String?
    /// which of `hits` fit, in the model's order, each with its reason
    func recallPicks(question: String, hits: [(title: String, url: URL, visited: Date, why: String)]) async -> [(index: Int, why: String)]?
    func iconIdeas(for text: String) async -> [String]?
    func settingTerms(for question: String) async -> [String]?
    func routingRule(from request: String, spaces: [String]) async -> RouteDraft?
    func secrets(among lines: [(text: String, line: String)]) async -> [Bool]?
    func folderName(shares: [String], titles: [String]) async -> String?
    func prewarmSorting() async
    func prewarmChores() async
    func reset() async
}

extension IntelligenceService {
    public func tidyTitle(pageTitle: String, host: String) async -> String? {
        await tidyTitle(pageTitle: pageTitle, host: host, context: nil, isFrontPage: false)
    }

    public func answer(question: String, pageText: String) async -> String? {
        await answer(question: question, pageText: pageText, actions: nil)
    }
}

/// the intelligence add-on's own self-tests, in a lab build; the app's harness runs a group by name
@MainActor public protocol IntelligenceSelfTests: AnyObject {
    /// the model's answer for a tab name and what survived filtering, kept apart for diagnosis
    func attemptTidyTitle(pageTitle: String, host: String, context: String?, isFrontPage: Bool) async -> (raw: String?, accepted: String?, rejection: String?)
    func lastFailure() async -> String?
    func selfTest(_ group: String, input: [String: String], record: @escaping @MainActor @Sendable (String, Bool, String) -> Void, note: @escaping @MainActor @Sendable (String) -> Void) async
}

/// one easel on disk
public struct EaselInfo: Identifiable, Sendable {
    public let id: String
    public var name: String
    public var edited: Date

    public init(id: String, name: String, edited: Date) {
        self.id = id
        self.name = name
        self.edited = edited
    }
}

/// what an import brought in
public struct EaselImport: Sendable {
    public var imported: [EaselInfo]
    /// easels an earlier import already brought
    public var already: Int
    /// easels and items this build can't read or show
    public var leftOut: Int
    /// what stayed out, whole or in part, as plain plural phrases with how many of each
    public var skipped: [String: Int] = [:]
    /// the export unpacked past its budget, so the import ended early
    public var stopped = false

    public init(imported: [EaselInfo] = [], already: Int = 0, leftOut: Int = 0) {
        self.imported = imported
        self.already = already
        self.leftOut = leftOut
    }
}

/// what a live capture finds on its page again; CSS pixels
public struct EaselLiveSource: Codable, Sendable, Equatable {
    public var selector: String
    /// the picture relative to the element's border box
    public var crop: CGRect
    /// the page's layout width when taken
    public var width: CGFloat
    /// the picture's rect in the document, used when `selector` finds nothing
    public var fallback: CGRect

    public init(selector: String, crop: CGRect, width: CGFloat, fallback: CGRect) {
        self.selector = selector
        self.crop = crop
        self.width = width
        self.fallback = fallback
    }
}

/// a live capture taken again: its PNG, or why there is none
public enum EaselSnapshot: Sendable, Equatable { case picture(Data), failed, signIn, waiting }

/// what the easels add-on asks of the app
@MainActor public protocol EaselHost: AnyObject {
    /// the easel's open tabs take its new name
    func renamed(_ id: String, to name: String)
    /// opens a link on `canvas` as a page link opens under the same keys, in Peek with none held
    func open(_ url: URL, from canvas: NSView, flags: NSEvent.ModifierFlags)
    /// whether a drag's source is a page or a view of an incognito window
    func isPrivate(_ source: Any?) -> Bool
    /// `live` taken again in a hidden page with the profile of the space showing `canvas`; `.waiting` while that
    /// canvas isn't on screen, its tab is private, its space is locked, or the Mac is in Low Power Mode
    func snapshot(_ live: EaselLiveSource, at url: URL, for canvas: NSView) async -> EaselSnapshot
    /// whether `url` is a video from a trusted player, which `play` can show
    func isVideo(_ url: URL) -> Bool
    /// plays `url`'s video over `frame`, in `canvas`'s view points, in place of any player on it; false when `url` isn't
    /// a trusted player's video, `canvas` isn't showing, or its tab is private or its space locked
    func play(_ url: URL, in canvas: NSView, frame: CGRect) -> Bool
    func movePlayer(in canvas: NSView, frame: CGRect)
    func stopPlayer(in canvas: NSView)
}

/// the easels add-on's half: the easels in a profile's folder, and the canvas over an easel's tab
@MainActor public protocol EaselService: AnyObject {
    /// a new empty easel in `folder`; nil when it can't be written
    func create(in folder: URL) -> EaselInfo?
    /// newest edit first
    func easels(in folder: URL) -> [EaselInfo]
    /// a canvas on the easel `id`; nil when `folder` holds none
    func canvas(_ id: String, in folder: URL) -> NSView?
    /// a link card under what the easel `id` holds; false when there is no such easel or it is full
    func addLink(_ url: URL, to id: String, in folder: URL) -> Bool
    /// moves the easel to the Trash
    func delete(_ id: String, in folder: URL)
    /// saves every open easel on the calling thread, for a quit
    func flushAll()
    /// the easels of an Arc export, its ZIP or a folder from it, added to `folder` unless an earlier import brought
    /// them; nil when `export` holds none
    func importArc(_ export: URL, into folder: URL) async -> EaselImport?
    /// a page picture (PNG) under what the easel holds, live when `live` is set; false when the easel is gone,
    /// full, or already holds 12 live captures
    func addCapture(_ png: Data, from url: URL, title: String, live: EaselLiveSource?, every: TimeInterval, to id: String, in folder: URL) -> Bool
    /// takes every live capture on `canvas` again, one after another; returns when done
    func refresh(_ canvas: NSView) async
    /// the steps of the easel under `canvas`, as the window's Undo and Redo reach them; `TimedSteps` too
    func steps(of canvas: NSView) -> UndoManager?
}

/// an undo stack that says when its next step to undo, and its next to redo, was done or last undone, in system uptime
@MainActor public protocol TimedSteps: AnyObject {
    var undoAt: TimeInterval? { get }
    var redoAt: TimeInterval? { get }
}

/// the easels add-on's own self-tests, in a lab build
@MainActor public protocol EaselSelfTests: AnyObject {
    func selfTest(_ group: String, in lab: CaptureLab) async
    /// a filled easel in `folder` for the store's pictures, laid out round `pictures` (the site's top, then its
    /// release notes); its id
    func stageDemo(in folder: URL, pictures: [Data]) -> String?
    /// picks the Pen on `canvas`, or Select again
    func holdPen(_ held: Bool, on canvas: NSView)
    /// drops `board` on `canvas` as a drag from `source` would; whether anything landed
    func drop(_ board: NSPasteboard, on canvas: NSView, from source: Any?) -> Bool
    /// where item `index`'s player goes on `canvas`, in view points; nil when it isn't a video card
    func playerFrame(ofItem index: Int, on canvas: NSView) -> CGRect?
}
