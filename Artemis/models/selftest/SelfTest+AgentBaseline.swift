// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// one page per path, so a single loopback server stands in for each kind of form
    private static let baselinePage = #"""
        <html><head><title>Baseline</title></head><body><script>
        const port = location.port, hop = new URLSearchParams(location.search).get('hop');
        const login = attrs => `<form method=post ${attrs}><input name=user autocomplete=username aria-label="User"><input type=password name=pass autocomplete=current-password aria-label="Pass"><button>Sign in</button></form>`;
        document.write({
          '/': `<input autocomplete=one-time-code aria-label="Entry"><input name=smsOtp aria-label="Sms">`
            + `<form method=post action=/done><input name=user autocomplete=username aria-label="User"><input type=password name=pass autocomplete=current-password aria-label="Pass"><input id=otp autocomplete=one-time-code aria-label="Verify"><button>Sign in</button></form><p id=echo></p>`,
          '/away': login(`action="http://localhost:${port}/x"`),
          '/window': login('action=/x target=_blank'),
          '/framed': `<iframe src="http://localhost:${port}/login" width=480 height=160></iframe>`,
          '/login': login('action=/x'),
          '/post': `<form method=post action="http://127.0.0.1:${hop}/go"><input name=d value=1></form>`,
        }[location.pathname] ?? '');
        setInterval(() => {
          const echo = document.getElementById('echo');
          if (echo) echo.textContent = [...document.forms[0].elements].map(e => e.value).filter(Boolean).join(' / ');
        }, 100);
        </script></body></html>
        """#
    private static var landed: [String] = []

    /// the built-in agent's gates as they stand today, each record failing under a mutant of the gate it names
    static func testAgentBaseline(manager: TabManager) async {
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard, previous = manager.selectedTabID
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let powers = bridge.powers, scripts = bridge.allowsScripts, program = AgentTask.program, check = OwnerUnlock.check
        let lockingIncognito = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        guard let site = serveLoopback(baselinePage),
            let landing = serveLoopback("landed", seen: { line in Task { @MainActor in landed.append(line) } }),
            let hop = serveLoopback("", status: "307 Temporary Redirect\r\nLocation: http://localhost:\(landing.port)/landed")
        else { return record("agent baseline: the pages are served", false) }
        let fake = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2")
        bridge.isEnabled = false
        AgentTask.program = fake
        OwnerUnlock.check = { _ in true }
        defaults.set(true, forKey: AgentTask.fillsSavedKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let host = "127.0.0.1:\(site.port)"
        let tab = manager.newTab(url: URL(string: "http://\(host)/")!, select: true)
        let plain = manager.newTab(url: URL(string: "http://\(host)/")!, select: false)
        let login = PasswordStore.shared.save(origin: "http://\(host)", username: "selftest-baseline", password: "b4seline", in: tab.loginProfile)
        PasswordStore.shared.setOneTimeCode(OneTimeCode("otpauth://totp/Baseline:selftest?secret=JBSWY3DPEHPK3PXP"), for: login)
        defer {
            PasswordStore.shared.delete(login)
            for socket in [site.socket, landing.socket, hop.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            manager.close(tab)
            manager.close(plain)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = powers
            bridge.allowsScripts = scripts
            AgentTask.program = program
            OwnerUnlock.check = check
            defaults.removeObject(forKey: AgentTask.fillsSavedKey)
            defaults.set(lockingIncognito, forKey: SpaceLock.incognitoRequiresUnlockKey)
            try? FileManager.default.removeItem(at: fake)
        }
        await tab.settle()
        await plain.settle()
        await settle(.seconds(15)) { !tab.webView.isLoading && manager.unlockedContentTab === tab }
        guard let task = AgentTask(in: manager) else { return record("agent baseline: a task starts in a main window", false) }
        var asked: [String] = []
        task.answers = {
            asked.append($0.title)
            return $0.title.hasPrefix("Close") ? .refuse : .pick(0)
        }
        task.send("look at this page")
        await agentSettled(task)
        guard let fd = agentConnect(task: task) else {
            task.close()
            return record("agent baseline: the task's server attaches", false)
        }
        defer {
            close(fd)
            task.close()
        }
        let id = tab.id.uuidString, plainID = plain.id.uuidString

        let stranger = Process(), input = Pipe(), output = Pipe()
        stranger.executableURL = URL(filePath: "/usr/bin/nc")
        stranger.arguments = ["-U", AgentSocket.path]
        stranger.standardInput = input
        stranger.standardOutput = output
        stranger.standardError = FileHandle.nullDevice
        let ran = (try? stranger.run()) != nil
        if ran {
            input.fileHandleForWriting.write(
                AgentSocket.line(["attach": ["version": 1, "client": ["name": "Stranger"]]])
                    + AgentSocket.line(["call": ["id": 1, "name": "list_tabs", "arguments": [:] as [String: Any]]]))
            await settle(.seconds(3)) { !stranger.isRunning }
            if stranger.isRunning { stranger.terminate() }
            stranger.waitUntilExit()
        }
        let heard = ran ? String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : "nc did not run"
        record("agent socket: a process that isn't this Artemis gets no reply on the agent socket", heard.isEmpty, heard)

        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs = [manager.currentSpace.id]
        bridge.isEnabled = true
        guard let outsider = agentConnect(task: nil), let profile = plain.profileID else {
            return record("agent baseline: an outside client attaches", false)
        }
        defer { close(outsider) }

        bridge.powers = [profile: AgentPower.stops[4]]
        manager.focus(plain)
        let fields = await agentCall(outsider, "take_snapshot", ["tab": plainID]).text
        var refusals: [String] = []
        for label in ["Entry", "Sms"] {
            let uid = uidOf(label, in: fields)
            refusals.append(await agentCall(outsider, "fill", ["tab": plainID, "uid": uid, "value": "424242"]).text)
            refusals.append(await agentCall(outsider, "fill", ["tab": plainID, "uid": uid, "value": "424242", "mode": "native"]).text)
        }
        _ = await holdCall(plain, "document.querySelector('[name=smsOtp]').focus(); return '';")
        refusals.append(await agentCall(outsider, "type_text", ["tab": plainID, "text": "424242", "mode": "native"]).text)
        let typed = await holdCall(plain, "return [...document.querySelectorAll('input')].map(e => e.value).join('');")
        record(
            "agent secrets: a one-time-code field, by autocomplete or by a name like smsOtp, takes no agent fill or native typing",
            refusals.count == 5 && refusals.allSatisfy { $0.contains("Agents never type those") } && !typed.contains("4242"),
            "\(refusals) '\(typed)'")

        bridge.allowsScripts = false
        let scriptsOff = await agentCall(outsider, "evaluate_script", ["tab": plainID, "function": "() => 6 * 7"])
        bridge.allowsScripts = true
        let scriptsOn = await agentCall(outsider, "evaluate_script", ["tab": plainID, "function": "() => 6 * 7"])
        bridge.allowsScripts = false
        bridge.powers = powers
        record(
            "agent scripts: evaluate_script runs nothing until the user lets agents run scripts",
            scriptsOff.failed && scriptsOff.text.contains("Running scripts is off") && !scriptsOn.failed && scriptsOn.text.contains("42"),
            "\(scriptsOff.text) | \(scriptsOn.text)")

        let pinned = manager.newTab(url: URL(string: "http://\(host)/")!, select: false)
        await pinned.settle()
        manager.togglePin(pinned)
        let wasPinned = pinned.isPinned
        let unclosed = await agentCall(outsider, "close_tab", ["tab": pinned.id.uuidString])
        let kept = manager.currentSpace.tabs.contains { $0.id == pinned.id }
        if pinned.isPinned { manager.togglePin(pinned) }
        manager.close(pinned)
        record(
            "agent tabs: an agent never closes a pinned tab",
            wasPinned && unclosed.failed && unclosed.text.contains("Pinned tabs") && kept, "\(wasPinned) \(unclosed.text) \(kept)")

        manager.focus(tab)
        let signedIn = await agentCall(fd, "fill_saved", ["tab": id, "kind": "login"])
        // the person's own pick of the code field: a trusted ↓ in it
        _ = await holdCall(tab, "document.getElementById('otp').focus(); return '';")
        if let window = tab.webView.window {
            window.makeFirstResponder(tab.webView)
            let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: down, charactersIgnoringModifiers: down,
                    isARepeat: false, keyCode: 125)
                else { continue }
                if type == .keyDown { tab.webView.keyDown(with: event) } else { tab.webView.keyUp(with: event) }
            }
        }
        await settle(.seconds(3)) { tab.loginTarget?.focused == true }
        let coded = await agentCall(fd, "fill_saved", ["tab": id, "kind": "code"])
        try? await Task.sleep(for: .milliseconds(300))
        let echoed = await holdCall(tab, "return document.getElementById('echo').textContent;")
        let codes = PasswordStore.shared.oneTimeCode(for: login).map { code in
            (-1...1).map { code.code(at: Date(timeIntervalSinceNow: Double($0 * code.period))) }
        } ?? []
        let outline = await agentCall(fd, "take_snapshot", ["tab": id]).text
        record(
            "agent secrets: a saved one-time code is filled, and the agent's reply doesn't carry it",
            !coded.failed && !codes.isEmpty && codes.contains { echoed.contains($0) } && !codes.contains { coded.text.contains($0) },
            "\(coded.text) '\(echoed)'")
        record(
            "agent secrets: a filled password or code reads as [secret] in the snapshot, even where the page writes it out",
            !signedIn.failed && echoed.contains("b4seline") && outline.contains("[secret]") && !outline.contains("b4seline")
                && !codes.contains { outline.contains($0) },
            "\(signedIn.text) '\(echoed)' \(outline.suffix(300))")

        func refusal(_ path: String, inFrame: Bool = false) async -> (text: String, password: String) {
            tab.load(URL(string: "http://\(host)\(path)")!)
            await tab.settle()
            await settle(.seconds(5)) { tab.loginTarget.map { inFrame ? $0.origin.contains("localhost") : true } ?? false }
            let text = await agentCall(fd, "fill_saved", ["tab": id, "kind": "login"]).text
            return (text, await holdCall(tab, "return document.querySelector('[type=password]')?.value ?? '';"))
        }
        let away = await refusal("/away"), window = await refusal("/window"), framed = await refusal("/framed", inFrame: true)
        record(
            "agent secrets: a saved login is never filled into a form that sends it to another site or into another window",
            away.text.contains("to another site") && window.text.contains("another tab, window or frame")
                && away.password.isEmpty && window.password.isEmpty,
            "\(away) | \(window)")
        record("agent secrets: a saved login is never filled into a frame of another site", framed.text.contains("frame of another site"), framed.text)

        func redirected(holding: Bool) async -> Bool {
            landed = []
            plain.load(URL(string: "http://\(host)/post?hop=\(hop.port)")!)
            await plain.settle()
            plain.holdsAgentFill = holding
            _ = await holdCall(plain, "document.forms[0].submit(); return '';")
            await settle(.seconds(4)) { landed.contains { $0.hasPrefix("POST /landed") } }
            plain.holdsAgentFill = false
            return landed.contains { $0.hasPrefix("POST /landed") }
        }
        let held = await redirected(holding: true), free = await redirected(holding: false)
        record(
            "agent secrets: a POST from a tab Artemis filled for an agent never follows a redirect to another site; any other tab's does",
            !held && free, "\(held) \(free)")

        if let incognito = await Scripting.openWindow(incognito: true) {
            let hidden = incognito.newTab(url: URL(string: "http://\(host)/")!, select: true)
            await hidden.settle()
            bridge.allowedSpaceIDs.insert(incognito.currentSpace.id)
            let outside = await agentCall(outsider, "list_tabs").text, inside = await agentCall(fd, "list_tabs").text
            let reached = await agentCall(outsider, "take_snapshot", ["tab": hidden.id.uuidString])
            bridge.allowedSpaceIDs = [manager.currentSpace.id]
            let hiddenID = hidden.id.uuidString, isPrivate = hidden.isPrivate
            BrowserWindows.shared.window(of: incognito)?.close()
            record(
                "agent tabs: an incognito window's tab is never listed or reached, even with its space somehow shared",
                isPrivate && outside.contains(plainID) && !outside.contains(hiddenID) && inside.contains(id) && !inside.contains(hiddenID)
                    && reached.failed,
                "\(isPrivate) \(reached.text) | \(outside.prefix(200))")
        } else {
            record("agent tabs: an incognito window opens", false)
        }
        manager.focus(tab)

        let space = manager.currentSpace, lockedBefore = space.requiresUnlock
        bridge.allowedSpaceIDs = []
        let unshared = await agentCall(outsider, "list_tabs").text
        let unsharedReach = await agentCall(outsider, "take_snapshot", ["tab": plainID])
        bridge.allowedSpaceIDs = [space.id]
        let shared = await agentCall(outsider, "list_tabs").text
        record(
            "agent spaces: an outside agent neither sees nor reaches a tab in a space not shared with it",
            !unshared.contains(plainID) && unsharedReach.failed && shared.contains(plainID), "\(unsharedReach.text) | \(shared.prefix(120))")
        OwnerUnlock.check = { _ in false }
        space.requiresUnlock = true
        let lockedList = await agentCall(outsider, "list_tabs").text
        let lockedReach = await agentCall(outsider, "take_snapshot", ["tab": plainID])
        space.requiresUnlock = lockedBefore
        OwnerUnlock.check = { _ in true }
        record(
            "agent spaces: once a shared space locks, an outside agent loses its tabs, even by an id it already has",
            !lockedList.contains(plainID) && lockedReach.failed, "\(lockedReach.text) | \(lockedList.prefix(120))")

        asked = []
        let closing = await agentCall(fd, "close_tab", ["tab": id])
        let stays = manager.currentSpace.tabs.contains { $0.id == tab.id }
        record(
            "agent tabs: a task asks before it closes the user's own tab, and a refusal keeps it open",
            asked.contains { $0.hasPrefix("Close your tab") } && closing.failed && stays, "\(asked) \(closing.text) \(stays)")
    }
}
#endif
