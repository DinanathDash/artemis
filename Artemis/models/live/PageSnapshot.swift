// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import WebKit

/// a live capture's page loaded in a web view no window shows, pictured once, then let go. Nobody can answer
/// the page, so whatever it asks is refused without a prompt
final class PageSnapshot: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let webView: WKWebView
    private var loaded: CheckedContinuation<Bool, Never>?
    private var signIn = false

    init(store: WKWebsiteDataStore, width: CGFloat) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = "Version/\(BrowserTab.currentSafariVersion) Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // WebRTC skips the profile's proxy
        configuration.preferences.setSPIValue(false, forKey: "peerConnectionEnabled")
        ContentBlocker.shared.addRules(to: configuration.userContentController)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: min(max(width, 320), 2560), height: 900), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// `live` pictured again at `url`, waiting up to 8 s for its element to hold still
    static func picture(_ live: EaselLiveSource, at url: URL, store: WKWebsiteDataStore) async -> EaselSnapshot {
        let page = PageSnapshot(store: store, width: live.width)
        defer {
            page.webView.stopLoading()
            page.webView.navigationDelegate = nil
            page.webView.uiDelegate = nil
        }
        guard await page.load(url) else { return page.signIn ? .signIn : .failed }
        var found: CGRect?
        var last: CGRect?
        var signIn = false
        for _ in 0..<16 {
            let read =
                try? await page.webView.callAsyncJavaScript(
                    script, arguments: ["selector": live.selector], in: nil, contentWorld: BrowserTab.captureWorld)
                as? [String: Any]
            signIn = read?["signIn"] as? Bool ?? false
            let n = read?["rect"] as? [Double]
            let now = n.flatMap { $0.count == 4 && $0[2] >= 1 && $0[3] >= 1 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
            if let now, now == last {
                found = now
                break
            }
            last = now
            try? await Task.sleep(for: .milliseconds(500))
        }
        if found == nil, signIn { return .signIn }
        var target = found.map { live.crop.offsetBy(dx: $0.minX, dy: $0.minY) } ?? live.fallback
        target.size.height = min(target.height, BrowserTab.captureStrip)
        guard target.width >= 1, target.height >= 1 else { return .failed }
        let configuration = WKPDFConfiguration()
        configuration.rect = target
        guard let pdf = try? await page.webView.pdf(configuration: configuration),
            let image = await BrowserTab.rasterised([pdf], size: target.size, screen: 2),
            let png = await BrowserTab.png(image, side: EaselPages.maxSide)
        else { return .failed }
        return .picture(png)
    }

    private static let script = """
        let el = null;
        try { el = document.querySelector(selector) } catch {}
        const r = el ? el.getBoundingClientRect() : null;
        return { rect: r ? [r.left + scrollX, r.top + scrollY, r.width, r.height] : null,
          signIn: !el && !!document.querySelector('input[type=password]') };
        """

    private func load(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.load(URLRequest(url: url, timeoutInterval: 20))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                self?.finish(false)
            }
        }
    }

    private func finish(_ ok: Bool) {
        loaded?.resume(returning: ok)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }

    /// the profile's VPN proxy gets the VPN's credentials, never macOS's own proxy-password dialog
    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.isProxy() || space.authenticationMethod == "NSURLAuthenticationMethodHTTPProxy",
            let answer = ExtensionProxyBridge.shared.proxyChallengeAnswer(
                space, in: ProfileStore.proxyProfile(of: self.webView.configuration.websiteDataStore))
        else { return completionHandler(.performDefaultHandling, nil) }
        completionHandler(answer.disposition, answer.credential)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { finish(false) }
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        if (error as NSError).code != NSURLErrorCancelled { finish(false) }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.targetFrame?.isMainFrame == true {
            ContentBlocker.shared.gate(preferences, for: action.request.url, ephemeral: false)
        }
        return (.allow, preferences)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        let status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
        if response.isForMainFrame, [401, 403].contains(status) { signIn = true }
        return response.canShowMIMEType && status < 400 ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        completionHandler(nil)
    }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        completionHandler(nil)
    }
}
