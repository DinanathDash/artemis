// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// a trusted player's embed page over a video card: its own throwaway store, pinned to the embed page,
/// with no window, download, permission or channel to the app
final class EaselPlayer: WKWebView, WKNavigationDelegate, WKUIDelegate {
    /// watch page → embed page, rebuilt from the video's id alone
    static var trusted: [(URL) -> URL?] = [{ EaselPlayer.youtube($0) }, { EaselPlayer.vimeo($0) }]

    static func embed(for url: URL) -> URL? { trusted.lazy.compactMap { $0(url) }.first }

    private static func youtube(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        var id: String?
        switch host {
        case "youtu.be": id = path.first
        case "youtube.com", "www.youtube.com", "m.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com":
            if path == ["watch"] {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            } else if path.count == 2, ["shorts", "embed", "live"].contains(path[0]) {
                id = path[1]
            }
        default: break
        }
        guard let id, id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        return URL(string: "https://www.youtube-nocookie.com/embed/\(id)?autoplay=1&rel=0")
    }

    private static func vimeo(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        let id: String? =
            switch host {
            case "vimeo.com", "www.vimeo.com": path.count == 1 ? path[0] : nil
            case "player.vimeo.com": path.count == 2 && path[0] == "video" ? path[1] : nil
            default: nil
            }
        guard let id, id.wholeMatch(of: /[0-9]{1,12}/) != nil else { return nil }
        return URL(string: "https://player.vimeo.com/video/\(id)?autoplay=1&dnt=1")
    }

    weak var tab: BrowserTab?
    let space: Space
    private let embed: URL

    init(embed: URL, tab: BrowserTab, space: Space) {
        self.embed = embed
        self.tab = tab
        self.space = space
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = ProfileStore.makePrivate(parent: space.profileID, followsProfile: true)
        configuration.applicationNameForUserAgent = "Version/\(BrowserTab.currentSafariVersion) Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        // WebRTC skips the profile's proxy
        configuration.preferences.setSPIValue(false, forKey: "peerConnectionEnabled")
        if configuration.preferences.responds(to: #selector(WKPreferencesPiPSPI._setAllowsPictureInPictureMediaPlayback(_:))) {
            unsafeBitCast(configuration.preferences, to: WKPreferencesPiPSPI.self)._setAllowsPictureInPictureMediaPlayback(false)
        }
        ContentBlocker.shared.addRules(to: configuration.userContentController)
        super.init(frame: .zero, configuration: configuration)
        isInspectable = false
        allowsLinkPreview = false
        allowsBackForwardNavigationGestures = false
        allowsMagnification = false
        navigationDelegate = self
        uiDelegate = self
        var request = URLRequest(url: embed)
        request.setValue("https://artemisbrowser.app/", forHTTPHeaderField: "Referer")
        load(request)
    }

    required init?(coder: NSCoder) { nil }

    /// copying is all its menu offers: no picture in picture, full screen, download or new window
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let kept: Set = ["WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink"]
        for item in menu.items where !kept.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
    }

    /// a person's click on a web link in the player's own page opens a tab; anything else is dropped
    private func open(_ action: WKNavigationAction) {
        guard (action.sourceFrame as WKFrameInfo?)?.isMainFrame == true, let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased()),
            action.spiValue(forKey: "_isUserInitiated") as? Bool == true, UserGesture.recent(in: self, within: 2) != nil
        else { return }
        tab?.onOpenLink?(url, .foregroundTab)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard !action.shouldPerformDownload, let url = action.request.url else { return (.cancel, preferences) }
        // subframes load freely; the main frame and new windows are pinned to the embed page
        guard action.targetFrame?.isMainFrame != false else {
            return (["http", "https", "about"].contains(url.scheme?.lowercased()) ? .allow : .cancel, preferences)
        }
        guard url.scheme == embed.scheme, url.host() == embed.host(), url.port == embed.port, url.path() == embed.path() else {
            open(action)
            return (.cancel, preferences)
        }
        ContentBlocker.shared.gate(preferences, for: url, ephemeral: false)
        return (.allow, preferences)
    }

    /// the profile's VPN proxy gets the VPN's credentials, never macOS's own proxy-password dialog
    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let protection = challenge.protectionSpace
        guard protection.isProxy() || protection.authenticationMethod == "NSURLAuthenticationMethodHTTPProxy",
            let answer = ExtensionProxyBridge.shared.proxyChallengeAnswer(protection, in: space.profileID)
        else { return completionHandler(.performDefaultHandling, nil) }
        completionHandler(answer.disposition, answer.credential)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 200
        return navigationResponse.canShowMIMEType && status < 400 ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        open(navigationAction)
        return nil
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) { decisionHandler(.deny) }

    func webView(
        _ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) { decisionHandler(.deny) }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) { completionHandler() }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) { completionHandler(false) }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) { completionHandler(nil) }
}
