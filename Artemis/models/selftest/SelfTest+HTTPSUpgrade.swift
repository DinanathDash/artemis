// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Network
import WebKit

extension SelfTest {
    /// an http address on the open web loads over https when the site has it, and falls back when it
    /// doesn't; a local one is left as asked
    static func testHTTPSUpgrade(manager: TabManager) async {
        func committed(_ address: String) async -> String {
            let tab = manager.newTab(url: URL(string: address)!, select: false)
            defer { manager.close(tab) }
            await settle(.seconds(20)) { tab.url != nil && !tab.isLoading }
            return tab.url?.absoluteString ?? "nothing (\(tab.loadError ?? "no error"))"
        }
        let upgraded = await committed("http://example.com/")
        record("https: an http link to a site with https loads over https", upgraded.hasPrefix("https://example.com"), upgraded)
        // a proxy on this Mac plays a site that answers http and refuses https
        let proxy = NoHTTPSProxy()
        let store = manager.selectedTab?.webView.configuration.websiteDataStore ?? .default()
        let routes = store.proxyConfigurations
        if let port = await proxy.start(), let endpoint = NWEndpoint.Port(rawValue: port) {
            store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: endpoint))]
            let fallback = await committed("http://nohttps.selftest.example/")
            store.proxyConfigurations = routes
            record(
                "https: a site without https is tried over https, then loads over http",
                fallback == "http://nohttps.selftest.example/" && Set(proxy.asked) == ["nohttps.selftest.example:443", "nohttps.selftest.example:80"],
                "\(fallback) after \(proxy.asked)")
        } else {
            record("https: a proxy starts", false)
        }
        proxy.stop()

        if let server = LiveLoopback(reply: { _, _ in
            let text = "<title>local</title>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)".utf8)
        }) {
            defer { server.close() }
            let local = await committed("http://127.0.0.1:\(server.port)/")
            record(
                "https: a local address loads over http, never tried over https first",
                local.hasPrefix("http://127.0.0.1") && server.heads.count == 1, "\(local) after \(server.heads.count) requests")
        } else {
            record("https: a loopback server starts", false)
        }
    }
}

/// an HTTP CONNECT proxy that serves a page to any host's port 80 and refuses every other port
final class NoHTTPSProxy {
    private var listener: NWListener?
    /// each tunnel asked for, as host:port
    private(set) var asked: [String] = []

    func start() async -> UInt16? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                connection.start(queue: .main)
                self.serve(connection)
            }
        }
        return await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled: continuation.resume(returning: nil)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener?.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
            MainActor.assumeIsolated {
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let words = head.split(separator: " ")
                guard !head.isEmpty else { return connection.cancel() }
                var reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 20\r\nConnection: close\r\n\r\n<title>plain</title>"
                var open = false
                if words.first == "CONNECT", words.count > 1 {
                    self.asked.append(String(words[1]))
                    open = words[1].hasSuffix(":80")
                    reply = open ? "HTTP/1.1 200 Connection Established\r\n\r\n" : "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n"
                }
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                    MainActor.assumeIsolated { open ? self.serve(connection) : connection.cancel() }
                })
            }
        }
    }
}
#endif
