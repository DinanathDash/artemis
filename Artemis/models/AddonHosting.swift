// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// the app's controls and its page imaging, as plug-ins reach them
final class AddonHosting: AddonDesign, CaptureHost {
    static let shared = AddonHosting()

    func tooltip(_ view: AnyView, _ text: String) -> AnyView { AnyView(view.tooltip(text)) }

    func tooltip(_ view: AnyView, _ text: String, keys: [String]) -> AnyView { AnyView(view.tooltip(text, keys: keys)) }

    func segments(_ title: String, selection: Binding<Int>, labels: [String], width: CGFloat?) -> AnyView {
        AnyView(GlassSegments(title: title, selection: selection, options: labels.enumerated().map { ($0.offset, $0.element) }, width: width))
    }

    func infoButton(_ text: String) -> AnyView { AnyView(InfoButton(text)) }

    func colorSwatch(_ color: Binding<Color>) -> AnyView { AnyView(ColorSwatchPicker(color: color)) }

    func trafficLights() -> AnyView { AnyView(TrafficLightMount()) }

    var trafficLightsSize: CGSize { CGSize(width: TrafficLightMount.width, height: TrafficLightMount.height) }

    func dragStrip() -> AnyView { AnyView(WindowDragStrip()) }

    func settingsRow(_ title: String, info: String, setting: String, control: AnyView) -> AnyView {
        AnyView(SettingsPlainRow(title: title, info: info) { control }.settingsAnchor(SettingID(rawValue: setting)))
    }

    private func tab(_ page: WKWebView) -> BrowserTab? { page.navigationDelegate as? BrowserTab }

    func image(_ area: CaptureArea, of page: WKWebView) async -> CGImage? { await tab(page)?.capture(area) }

    func elementRect(at point: CGPoint, levels: Int, of page: WKWebView) async -> CGRect? {
        await tab(page)?.elementRect(at: point, levels: levels)
    }

    func isPrivate(_ page: WKWebView) -> Bool { tab(page)?.isPrivate ?? true }

    func title(of page: WKWebView) -> String { tab(page)?.displayTitle ?? "" }

    var capturesFolder: URL { CaptureLibrary.folder }

    var downloadsFolder: URL { DownloadManager.folder }

    func freshFile(named title: String, in directory: URL) -> URL { CaptureLibrary.freshFile(named: title, in: directory) }

    var secretsAsked: Int { Addons.intelligence?.secretsAsked ?? 0 }

    func secrets(among lines: [(String, String)]) async -> [Bool]? {
        // never a server's model: a capture's text stays on this Mac
        guard Addons.canRun(IntelligenceKeys.captureSecrets, inPrivate: true) else { return nil }
        return await Addons.intelligence?.secrets(among: lines.map { (text: $0.0, line: $0.1) })
    }
}

nonisolated final class IntelligenceHosting: IntelligenceHost {
    /// the one keychain service this add-on reaches: the intelligence add-on's engine keys, nothing for any other
    private let keeps: String?
    init(_ id: Addons.ID) { keeps = id == .intelligence ? "\(Keychain.owner) Intelligence" : nil }
    func log(_ line: String) { debugLog(line) }
    var keychainOwner: String { Keychain.owner }
    func secret(_ service: String, _ account: String) -> Data? { service == keeps ? Keychain.secret(service, account) : nil }
    func putSecret(_ service: String, _ account: String, _ secret: Data) {
        if service == keeps { _ = Keychain.put(service, account, secret) }
    }
    func deleteSecret(_ service: String, _ account: String) { if service == keeps { Keychain.delete(service, account) } }
    func rule(_ pattern: String, matches url: URL) -> Bool { RoutingRule(pattern: pattern, spaceID: UUID()).matches(url) }
}

extension Addons {
    /// the capture plug-in, while it is added and loaded
    static var capture: CaptureService? { AddonPlugins.shared.service(.capture) }
    /// the intelligence plug-in, while it is added and loaded
    static var intelligence: IntelligenceService? { AddonPlugins.shared.service(.intelligence) }

    /// `key`'s feature is switched on, with the add-on and a model to run it
    static func canRun(_ key: String, inPrivate: Bool = false) -> Bool { intelligence?.canRun(key, inPrivate: inPrivate) ?? false }
}
