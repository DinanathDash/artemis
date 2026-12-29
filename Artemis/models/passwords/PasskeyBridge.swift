// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import CryptoKit
import WebKit

/// WebAuthn `publicKey` requests answered by `Passkeys` in place of WebKit's own ceremony, which
/// needs an entitlement local builds can't carry. Origin, rpId, client data, gesture and owner
/// checks are all enforced natively.
final class PasskeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = PasskeyBridge()
    /// seconds a click or key press stays good for starting a ceremony (covers slow challenge fetches)
    private static let gestureWindow: TimeInterval = 30
    /// seconds between one ceremony's end and the next one's start, per tab
    private static let spacing: TimeInterval = 0.5
    /// seconds a refusal that showed nothing waits before the page hears it
    private static let refusalDelay: Duration = .seconds(2)
    private static let localNote =
        "Passkeys made in Artemis stay on this Mac only. Passkeys from Apple Passwords need Apple's browser passkey entitlement."

    private enum Outcome {
        case done([String: Any])
        /// the person verified, and the site already holds one of this Mac's passkeys
        case excluded
        case unsupported(String)
        case refused(prompted: Bool, message: String? = nil)
    }

    /// when each tab's last ceremony ended; the next needs a gesture made after it
    private var finished: [BrowserTab.ID: Date] = [:]
    private var busy: Set<BrowserTab.ID> = []
    /// a conditional request, held until the login suggestions pick a passkey or its page goes
    private struct Waiting {
        let origin: String
        let requestID: String?
        let rpID: String
        let allowed: Set<String>
        let pick: CheckedContinuation<SavedPasskey?, Never>
    }
    private var waiting: [BrowserTab.ID: Waiting] = [:]
    /// UV is claimed only for a ceremony that made its own owner check, which every policy but Never
    /// does; the gesture is always UP
    private static var verifies: Bool { OwnerUnlock.Kind.passwords.policy != .never }

    static func install(into controller: WKUserContentController) {
        controller.addScriptMessageHandler(shared, contentWorld: .page, name: PasskeyPage.messageName)
        controller.addUserScript(
            WKUserScript(source: PasskeyPage.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        UserGesture.watch()
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        switch await run(message) {
        case .done(let reply):
            return (reply, nil)
        case .excluded:
            return (["error": "InvalidStateError", "message": "This account already has a passkey here."], nil)
        case .unsupported(let detail):
            return (["error": "NotSupportedError", "message": detail], nil)
        case .refused(let prompted, let detail):
            if !prompted { try? await Task.sleep(for: Self.refusalDelay) }
            return (
                ["error": "NotAllowedError", "message": detail ?? "The operation either timed out or was not allowed."],
                nil)
        }
    }

    private func run(_ message: WKScriptMessage) async -> Outcome {
        let frame = message.frameInfo
        guard let webView = message.webView,
            let tab = webView.navigationDelegate as? BrowserTab, tab.webView === webView,
            let body = message.body as? [String: Any], let type = body["type"] as? String, !tab.refusesHeld()
        else { return .refused(prompted: false) }
        let origin = SitePermissionStore.originString(frame.securityOrigin)
        if type == "cancel" {
            let requestID = body["requestId"] as? String
            if let current = waiting[tab.id], current.origin == origin,
                requestID == nil || current.requestID == requestID
            {
                answer(nil, for: tab.id)
            }
            return .refused(prompted: true)
        }
        let host = frame.securityOrigin.host.lowercased()
        let rpID = ((body["rpId"] as? String) ?? host).lowercased()
        guard let challenge = (body["challenge"] as? String).flatMap(Data.init(base64URL:)), !challenge.isEmpty else {
            debugLog("passkeys: refused \(type) for \(origin) — missing challenge")
            return .refused(prompted: false)
        }
        let topOrigin = tab.topOrigin
        let crossOrigin = !frame.isMainFrame && topOrigin != nil && topOrigin != origin
        let topSecure = !crossOrigin || topOrigin.map(PasswordStore.isSecure) == true
        guard PasswordStore.isSecure(origin), topSecure, tab.offersCredentials(to: origin),
            Passkeys.isValid(rpID: rpID, for: host)
        else {
            debugLog("passkeys: refused \(type) for \(origin) (rpId \(rpID)) — origin/rpId rejected")
            return .refused(prompted: false)
        }
        let clientData = { (kind: String) in
            Passkeys.clientDataJSON(
                type: kind, challenge: challenge.base64URL, origin: origin,
                crossOrigin: crossOrigin, topOrigin: crossOrigin ? topOrigin : nil)
        }
        // the pick in Artemis's own list is this ceremony's gesture
        if type == "get", body["conditional"] as? Bool == true {
            let id = tab.id
            let requestID = body["requestId"] as? String
            answer(nil, for: id)
            let picked = await withCheckedContinuation {
                waiting[id] = Waiting(
                    origin: origin, requestID: requestID, rpID: rpID,
                    allowed: Set(body["allow"] as? [String] ?? []), pick: $0)
                if !offered(to: origin, in: tab).isEmpty {
                    Task { [weak self, weak tab] in
                        guard let self, let tab,
                            let current = self.waiting[id], current.origin == origin, current.requestID == requestID
                        else { return }
                        await PasswordAutofill.shared.trackKeys(in: frame, origin: origin, of: tab, optional: true)
                    }
                }
            }
            guard let picked, !Task.isCancelled, tab.offersCredentials(to: origin) else {
                return .refused(prompted: true)
            }
            return await sign(with: picked, rpID: rpID, origin: origin, tab: tab, clientData: clientData("webauthn.get"))
        }
        let now = Date()
        let last = finished[tab.id] ?? .distantPast
        guard let pressed = UserGesture.recent(in: webView, within: Self.gestureWindow), pressed > last else {
            debugLog("passkeys: refused \(type) for \(rpID) — no recent user gesture within \(Int(Self.gestureWindow))s")
            return .refused(prompted: false, message: "No recent click or key press was detected. Click the button again.")
        }
        guard now.timeIntervalSince(last) > Self.spacing else {
            debugLog("passkeys: refused \(type) for \(rpID) — retry too soon")
            return .refused(prompted: false)
        }
        guard busy.insert(tab.id).inserted else {
            debugLog("passkeys: refused \(type) for \(rpID) — ceremony already in progress")
            return .refused(prompted: false, message: "Another passkey prompt is already open in this tab.")
        }
        defer {
            busy.remove(tab.id)
            let doneAt = Date()
            let cutoff = doneAt.addingTimeInterval(-max(Self.gestureWindow, Self.spacing))
            finished = finished.filter { $0.value > cutoff }
            finished[tab.id] = doneAt
        }
        switch type {
        case "create": return await create(body, rpID: rpID, origin: origin, tab: tab, clientData: clientData("webauthn.create"))
        case "get": return await get(body, rpID: rpID, origin: origin, tab: tab, clientData: clientData("webauthn.get"))
        default: return .refused(prompted: false)
        }
    }

    /// the passkeys the conditional request waiting in `tab` would take from `origin`'s page
    func offered(to origin: String, in tab: BrowserTab) -> [SavedPasskey] {
        guard let request = waiting[tab.id], request.origin == origin else { return [] }
        return PasswordStore.shared.passkeys(in: tab.loginProfile).filter {
            $0.rpID == request.rpID && (request.allowed.isEmpty || request.allowed.contains($0.id))
        }
    }

    /// ends the tab's waiting conditional request: signed with `passkey`, or refused
    func answer(_ passkey: SavedPasskey?, for tab: BrowserTab.ID) {
        waiting.removeValue(forKey: tab)?.pick.resume(returning: passkey)
    }

    private func create(_ body: [String: Any], rpID: String, origin: String, tab: BrowserTab, clientData: Data) async -> Outcome {
        let algorithms = body["algorithms"] as? [Int] ?? []
        let chosenAlg: Int
        if algorithms.isEmpty || algorithms.contains(Passkeys.es256) {
            chosenAlg = Passkeys.es256
        } else if algorithms.contains(Passkeys.rs256) {
            chosenAlg = Passkeys.rs256
        } else {
            debugLog("passkeys: unsupported algorithms \(algorithms) for \(rpID)")
            return .unsupported("This site requested an unsupported passkey algorithm.")
        }
        let user = body["user"] as? [String: Any] ?? [:]
        guard !tab.isPrivate else {
            return .refused(prompted: true, message: "Passkeys cannot be created in an incognito window.")
        }
        guard let handle = (user["id"] as? String).flatMap(Data.init(base64URL:)), (1...64).contains(handle.count)
        else { return .refused(prompted: false) }
        let name = PasskeyPage.clean(user["name"] as? String ?? "")
        // every ceremony asks on screen, so an unlock still in its window never acts for a page unseen
        guard let window = tab.webView.window else {
            debugLog("passkeys: refused create for \(rpID) — tab has no window")
            return .refused(prompted: false)
        }
        let confirm = NSAlert()
        confirm.messageText = "Create a passkey for \(rpID)" + (name.isEmpty ? "?" : " as \u{201C}\(name)\u{201D}?")
        confirm.informativeText = Self.localNote
        // click-only: a Return typed for the page must not answer for the person
        confirm.addButton(withTitle: "Continue").keyEquivalent = ""
        confirm.addButton(withTitle: "Cancel")
        guard await confirm.beginSheetModal(for: window) == .alertFirstButtonReturn,
            !Task.isCancelled, tab.webView.window != nil, tab.offersCredentials(to: origin),
            await OwnerUnlock.authenticate(
                .passwords, "create a passkey for \(rpID) as \u{201C}\(name)\u{201D}"),
            !Task.isCancelled, tab.offersCredentials(to: origin)
        else { return .refused(prompted: true) }
        let store = PasswordStore.shared
        let excluded = Set(body["exclude"] as? [String] ?? [])
        if store.passkeys(in: tab.loginProfile).contains(where: { $0.rpID == rpID && excluded.contains($0.id) }) {
            await Self.inform(tab, "You already have a passkey for \(rpID) in Artemis.")
            return .excluded
        }

        let verified = Self.verifies
        guard let made = await Self.makeCredential(rpID: rpID, algorithm: chosenAlg, verified: verified),
            !Task.isCancelled, tab.offersCredentials(to: origin)
        else { return .refused(prompted: true) }
        guard store.add(
            SavedPasskey(
                id: made.id.base64URL, rpID: rpID, userHandle: handle.base64URL, userName: name,
                displayName: PasskeyPage.clean(user["displayName"] as? String ?? ""), created: Date(),
                enclave: made.enclave, profileID: PasswordStore.stored(tab.loginProfile),
                algorithm: chosenAlg == Passkeys.es256 ? nil : chosenAlg),
            key: made.blob)
        else { return .refused(prompted: true) }
        return .done([
            "id": made.id.base64URL, "clientDataJSON": clientData.base64URL,
            "attestationObject": Passkeys.attestationObject(made.authData).base64URL,
            "authenticatorData": made.authData.base64URL, "publicKey": made.publicKeyDER.base64URL,
            "algorithm": chosenAlg,
        ])
    }

    private func get(_ body: [String: Any], rpID: String, origin: String, tab: BrowserTab, clientData: Data) async -> Outcome {
        let store = PasswordStore.shared
        let allowed = Set(body["allow"] as? [String] ?? [])
        let candidates = store.passkeys(in: tab.loginProfile).filter {
            $0.rpID == rpID && (allowed.isEmpty || allowed.contains($0.id))
        }
        guard !candidates.isEmpty else {
            await Self.inform(tab, "Artemis has no passkey for \(rpID).")
            return .refused(prompted: true)
        }
        guard let passkey = await Self.choose(candidates, rpID, tab),
            !Task.isCancelled, tab.offersCredentials(to: origin)
        else { return .refused(prompted: true) }
        return await sign(with: passkey, rpID: rpID, origin: origin, tab: tab, clientData: clientData)
    }

    private func sign(with passkey: SavedPasskey, rpID: String, origin: String, tab: BrowserTab, clientData: Data) async -> Outcome {
        let authData = Passkeys.authenticatorData(rpID: rpID, verified: Self.verifies)
        guard
            await OwnerUnlock.authenticate(
                .passwords, "sign in to \(rpID) as \u{201C}\(PasskeyPage.clean(passkey.userName))\u{201D}"),
            !Task.isCancelled, tab.offersCredentials(to: origin),
            let blob = PasswordStore.shared.passkeyKey(passkey),
            let signature = await Self.signData(
                authData: authData, clientData: clientData, blob: blob, enclave: passkey.enclave,
                algorithm: passkey.coseAlgorithm),
            !Task.isCancelled, tab.offersCredentials(to: origin)
        else { return .refused(prompted: true) }
        return .done([
            "id": passkey.id, "clientDataJSON": clientData.base64URL,
            "authenticatorData": authData.base64URL, "signature": signature.base64URL,
            "userHandle": passkey.userHandle,
        ])
    }

    private nonisolated struct GeneratedCredential: Sendable {
        let id: Data
        let blob: Data
        let enclave: Bool
        let publicKeyDER: Data
        let authData: Data
    }

    /// Key generation (especially 2048-bit RSA and Secure Enclave IPC) runs off the main actor.
    @concurrent private nonisolated static func makeCredential(
        rpID: String, algorithm: Int, verified: Bool
    ) async -> GeneratedCredential? {
        var id = Data(count: 16)
        guard id.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess
        else { return nil }
        if algorithm == Passkeys.rs256 {
            guard let rsa = Passkeys.makeRSAKey() else { return nil }
            let authData = Passkeys.authenticatorData(
                rpID: rpID, verified: verified, credential: (id, Data()), coseKey: rsa.cose)
            return GeneratedCredential(id: id, blob: rsa.blob, enclave: false, publicKeyDER: rsa.spki, authData: authData)
        }
        let key = Passkeys.makeKey()
        let authData = Passkeys.authenticatorData(
            rpID: rpID, verified: verified, credential: (id, key.publicKey.rawRepresentation))
        return GeneratedCredential(
            id: id, blob: key.blob, enclave: key.enclave, publicKeyDER: key.publicKey.derRepresentation, authData: authData)
    }

    /// Signing (RSA or Secure Enclave IPC) runs off the main actor so other tabs stay responsive.
    @concurrent private nonisolated static func signData(
        authData: Data, clientData: Data, blob: Data, enclave: Bool, algorithm: Int
    ) async -> Data? {
        try? Passkeys.sign(authData: authData, clientData: clientData, blob: blob, enclave: enclave, algorithm: algorithm)
    }

    private static func inform(_ tab: BrowserTab, _ text: String) async {
        guard let window = tab.webView.window else { return }
        let alert = NSAlert()
        alert.messageText = text
        alert.informativeText = localNote
        _ = await alert.beginSheetModal(for: window)
    }

    private static func choose(_ passkeys: [SavedPasskey], _ rpID: String, _ tab: BrowserTab) async
        -> SavedPasskey?
    {
        guard let window = tab.webView.window else { return nil }
        let alert = NSAlert()
        alert.messageText = "Sign in to \(rpID)"
        alert.informativeText = "Choose the account to use."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        for passkey in passkeys {
            let name = PasskeyPage.clean(passkey.userName), display = PasskeyPage.clean(passkey.displayName)
            picker.menu?.addItem(withTitle: display.isEmpty ? name : "\(name) — \(display)", action: nil, keyEquivalent: "")
        }
        alert.accessoryView = picker
        alert.addButton(withTitle: "Continue").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        let index = picker.indexOfSelectedItem
        return passkeys.indices.contains(index) ? passkeys[index] : nil
    }
}
