// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// `pointerlock`: pages can acquire pointer lock via WKUIDelegate SPI, Peek yields Esc while locked,
    /// and unhandled non-Command game keys on a focused page never reach `NSWindow.noResponder(for:)` to beep.
    static func testPointerLock(manager: TabManager) async {
        final class NoBeepProbeWindow: NSWindow {
            var noResponderKeyDowns = 0
            override func noResponder(for eventSelector: Selector) {
                if eventSelector == #selector(NSResponder.keyDown(with:)) { noResponderKeyDowns += 1 }
            }
        }
        final class SuperKeyProbeView: NSView {
            var receivedKeyDowns = 0
            override func keyDown(with event: NSEvent) {
                receivedKeyDowns += 1
                super.keyDown(with: event)
            }
        }

        let probeTab = BrowserTab()
        let respondsRequest = probeTab.responds(to: Selector(("_webViewDidRequestPointerLock:completionHandler:")))
        let respondsLose = probeTab.responds(to: Selector(("_webViewDidLosePointerLock:")))
        let respondsLegacy = probeTab.responds(to: Selector(("_webViewRequestPointerLock:")))
        record(
            "pointer lock: BrowserTab implements completion-handler SPI without the legacy selector",
            respondsRequest && respondsLose && !respondsLegacy,
            "request \(respondsRequest), lose \(respondsLose), legacy \(respondsLegacy)")

        // 1. Unhandled plain keys reach the page without hitting NSWindow.noResponder(for: keyDown:)
        let probeWindow = NoBeepProbeWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled], backing: .buffered, defer: false)
        probeWindow.isReleasedWhenClosed = false
        let outer = SuperKeyProbeView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        outer.addSubview(host)
        probeWindow.contentView = outer
        host.tab = probeTab
        host.host(probeTab.webView, borrowed: false)
        let keyHTML = """
            <html><body>
            <script>
            window.keys = 0;
            addEventListener('keydown', () => { window.keys++; });
            </script>
            </body></html>
            """
        await load(probeTab, html: keyHTML)
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(probeWindow)
        await settle(.seconds(5)) { NSApp.isActive && probeWindow.isKeyWindow }
        probeWindow.makeFirstResponder(probeTab.webView)
        if let wDown = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: probeWindow.windowNumber,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)
        {
            probeWindow.sendEvent(wDown)
        }
        await settle(.seconds(2)) {
            ((try? await probeTab.webView.evaluateJavaScript("window.keys")) as? Int ?? 0) > 0
        }
        // Let WebKit's doneWithKeyEvent pass 2 finish bubbling back to AppKit
        try? await Task.sleep(for: .milliseconds(250))
        let seenKeys = (try? await probeTab.webView.evaluateJavaScript("window.keys")) as? Int ?? 0
        let plainSuper = outer.receivedKeyDowns
        let plainBeeps = probeWindow.noResponderKeyDowns

        if let cmdUnbound = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option, .control],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: probeWindow.windowNumber,
            context: nil, characters: "\\", charactersIgnoringModifiers: "\\", isARepeat: false, keyCode: 42)
        {
            host.keyDown(with: cmdUnbound)
        }
        let cmdSuper = outer.receivedKeyDowns
        probeTab.webView.removeFromSuperview()
        host.tab = nil
        probeWindow.close()
        probeTab.retire()
        record(
            "game keys: unhandled non-Command page keyDown reaches JS without beeping while Command keys pass through",
            seenKeys == 1 && plainSuper == 0 && plainBeeps == 0 && cmdSuper == 1,
            "keys \(seenKeys), plainSuper \(plainSuper), plainNoResponder \(plainBeeps), cmdSuper \(cmdSuper)")

        // 2. Live pointer lock in the browser window, command bar refusal, navigation reset, and Peek Esc yield
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("pointer lock: browser window is up", false)
        }
        let previous = manager.selectedTabID
        manager.isCommandBarVisible = false
        becomeKey(window)

        let lockHTML = """
            <html><body style='margin:0'>
            <div id='pad' style='position:fixed;inset:0'></div>
            <script>
            window.lockState = 'idle';
            window.lockError = '';
            document.addEventListener('pointerlockchange', () => {
              window.lockState = document.pointerLockElement ? 'locked' : 'unlocked';
            });
            document.addEventListener('pointerlockerror', () => {
              window.lockError = 'error';
            });
            document.getElementById('pad').addEventListener('click', () => {
              const p = document.getElementById('pad').requestPointerLock?.();
              if (p && p.catch) p.catch(e => { window.lockError = e.name + ':' + e.message; });
            });
            </script>
            </body></html>
            """
        guard let served = serveLoopback(lockHTML) else {
            return record("pointer lock: test page is served", false)
        }
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
        }

        let url = URL(string: "http://127.0.0.1:\(served.port)/")!
        let tab = manager.newTab(select: true, opensBar: false)
        defer {
            manager.closePeek()
            manager.isCommandBarVisible = false
            manager.close(tab)
            manager.selectedTabID = previous
        }
        tab.load(url)
        await settle(.seconds(5)) { tab.webView.window === window && !tab.isLoading && tab.url == url }

        // Command bar visible rejects delegate requests
        manager.isCommandBarVisible = true
        var refused = true
        tab._webViewDidRequestPointerLock(tab.webView, completionHandler: { refused = $0 })
        manager.isCommandBarVisible = false
        record(
            "pointer lock: refused while command bar is open",
            !refused && !tab.isPointerLocked,
            "allowed \(refused), locked \(tab.isPointerLocked)")

        // Delegate grant clears hovered link, skips EdgeOverhang WindowServer asks, and resets on navigation commit
        if window.isKeyWindow {
            manager.hoveredLinkURL = URL(string: "https://hover.pointerlock.selftest.example/")
            let mid = tab.webView.convert(NSPoint(x: tab.webView.bounds.midX, y: tab.webView.bounds.midY), to: nil)
            if let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: mid, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            {
                tab.webView.mouseDown(with: down)
            }
            var granted = false
            tab._webViewDidRequestPointerLock(tab.webView, completionHandler: { granted = $0 })
            let hoverCleared = manager.hoveredLinkURL == nil
            EdgeOverhang.asked = []
            if let move = NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: 40, y: 40), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            {
                NSApp.sendEvent(move)
            }
            let overhangSkipped = !EdgeOverhang.asked.contains(ObjectIdentifier(window))
            let ctrlWSkipsMenu = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .control,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13
            ).map { !AppDelegate.isTabSwitchKey($0) } == true
            let diag = "win=\(tab.webView.window === window) key=\(window.isKeyWindow) hidden=\(tab.webView.isHiddenOrHasHiddenAncestor) shown=\(manager.selectedTab === tab) url=\(tab.url?.absoluteString ?? "nil") err=\(tab.loadError ?? "none")"
            let wasLocked = granted && tab.isPointerLocked
            await navigate(tab, to: URL(string: "https://reset.pointerlock.selftest.example/")!)
            record(
                "pointer lock: navigation commit clears active lock state, suppresses hover and edge overhang IPC",
                wasLocked && !tab.isPointerLocked && hoverCleared && overhangSkipped && ctrlWSkipsMenu,
                "granted \(wasLocked), after commit \(tab.isPointerLocked), hoverCleared \(hoverCleared), overhangSkipped \(overhangSkipped), ctrlW \(ctrlWSkipsMenu) (\(diag))")
            tab.load(url)
            await settle(.seconds(5)) { tab.webView.window === window && !tab.isLoading && tab.url == url }
        }

        becomeKey(window)
        if window.isKeyWindow {
            await pressNatively(on: tab.webView)
            await settle(.seconds(3)) {
                guard tab.isPointerLocked else { return false }
                return ((try? await tab.webView.evaluateJavaScript("window.lockState")) as? String) == "locked"
            }
            let lockedJS = (try? await tab.webView.evaluateJavaScript("document.pointerLockElement !== null")) as? Bool == true
            let managerLocked = manager.hasPointerLock
            _ = try? await tab.webView.evaluateJavaScript("document.exitPointerLock()")
            await settle(.seconds(3)) { !tab.isPointerLocked }
            let unlockedJS = (try? await tab.webView.evaluateJavaScript("document.pointerLockElement === null")) as? Bool == true
            let err = (try? await tab.webView.evaluateJavaScript("window.lockError")) as? String ?? ""
            record(
                "pointer lock: click acquires lock and exitPointerLock releases it",
                lockedJS && managerLocked && unlockedJS && !tab.isPointerLocked && !manager.hasPointerLock,
                "lockedJS \(lockedJS), manager \(managerLocked), unlockedJS \(unlockedJS), tabLocked \(tab.isPointerLocked), err '\(err)'")

            // Peek Esc yields to pointer lock while active, then closes Peek once unlocked
            manager.peek(url)
            await settle(.seconds(5)) { manager.peekTab?.webView.window === window && manager.peekTab?.isLoading == false }
            if let peek = manager.peekTab {
                await pressNatively(on: peek.webView)
                await settle(.seconds(3)) { peek.isPointerLocked }
                if peek.isPointerLocked {
                    if let esc = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53)
                    {
                        NSApp.sendEvent(esc)
                    }
                    let stayedOpen = manager.peekTab === peek
                    _ = try? await peek.webView.evaluateJavaScript("document.exitPointerLock()")
                    await settle(.seconds(3)) { !peek.isPointerLocked }
                    if let esc2 = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53)
                    {
                        NSApp.sendEvent(esc2)
                    }
                    record(
                        "pointer lock: Peek Esc releases lock instead of closing Peek, then second Esc closes Peek",
                        stayedOpen && manager.peekTab == nil,
                        "stayedOpen \(stayedOpen), peekClosed \(manager.peekTab == nil)")
                } else {
                    note("pointer lock: Peek did not acquire pointer lock in lab")
                }
            }
        } else {
            note("pointer lock: live pointer lock check skipped (lab window not key)")
        }
    }
}
#endif
