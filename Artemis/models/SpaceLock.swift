// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// which spaces asking for Touch ID are open right now — incognito windows'
/// included. Every one of them locks again the moment Artemis stops being the active app
@MainActor
@Observable
final class SpaceLock {
    static let shared = SpaceLock()

    /// Settings › Privacy & Security: every incognito window asks for Touch ID once Artemis has been away
    static let incognitoRequiresUnlockKey = "incognitoRequiresUnlock"

    private var unlocked: Set<UUID> = []
    /// bumped each time `relock()` runs so a dismissed lock prompt can ask again on return
    private(set) var relockGeneration = 0
    /// bumped when an active prompt is declined so the key window doesn't immediately re-ask
    private(set) var declinedEpoch = 0
    @ObservationIgnored private(set) var lastDeclinedID: Space.ID?
    /// spaces another device stopped locking: the lock comes off here at the next unlock
    var lockOffElsewhere: Set<UUID> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        observers = [
            NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    guard !OwnerUnlock.isPrompting else { return }
                    SpaceLock.shared.relock()
                }
            },
            // under an owner sheet, another app with a Dock tile taking focus locks; the sheet's own agent has none
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let other = app.map { $0.activationPolicy == .regular && $0.processIdentifier != getpid() } ?? false
                MainActor.assumeIsolated {
                    if other, OwnerUnlock.isPrompting { SpaceLock.shared.relock() }
                }
            },
        ]
    }

    /// locks every space again, as when the app loses focus
    func relock() {
        relockGeneration += 1
        lastDeclinedID = nil
        unlocked.removeAll()
        let player = BrowserCore.shared.miniPlayer
        if let tab = player.tab, tab.manager?.space(of: tab).map(isLocked) == true {
            player.exitIfActive(for: tab)
        }
        for manager in BrowserWindows.shared.allManagers {
            if manager.currentSpace.requiresUnlock { manager.closePeek() }
            if manager.easelCaptureDraft?.space.requiresUnlock == true { manager.endEaselCapture() }
            for space in manager.spaces + [manager.currentSpace] where space.requiresUnlock {
                for page in space.tabs.compactMap(\.madeWebView) {
                    AddonPlugins.shared.locked(page)
                    page.isInspectable = false
                }
            }
        }
        BrowserWindows.shared.current?.offerHandoff()
    }

    func isLocked(_ space: Space) -> Bool { space.requiresUnlock && !unlocked.contains(space.id) }

    /// the spaces locked right now, whose visits history leaves out until they open
    var lockedIDs: Set<UUID> { Set(BrowserCore.shared.spaces.lazy.filter(isLocked).map(\.id)) }

    /// `tab`, or nil while it is locked `space`'s own page
    func unlocked(_ tab: BrowserTab?, in space: Space?) -> BrowserTab? {
        tab.flatMap { $0.isEssential || space.map(isLocked) != true ? $0 : nil }
    }

    /// done by the person at the keyboard, so the space starts unlocked
    func requireUnlock(for space: Space) {
        space.requiresUnlock = true
        unlocked.insert(space.id)
        UserScriptWorld.reopen()
        Task { await BrowserCore.shared.profile(of: space).forgetPageText(visitedIn: [space.id]) }
    }

    /// a space locked right now keeps its lock unless the owner passes the check
    func stopRequiringUnlock(for space: Space) async {
        guard await unlock(space, to: "stop locking the \u{201C}\(space.name)\u{201D} space") else { return }
        space.requiresUnlock = false
    }

    /// applies to incognito windows already open as well as new ones. while one is locked,
    /// turning it off needs the owner, and stays on when they refuse
    func setIncognitoRequiresUnlock(_ on: Bool) async {
        if !on, let shut = incognitoSpaces.first(where: isLocked),
            !(await unlock(shut, to: "stop locking incognito windows"))
        {
            return
        }
        UserDefaults.standard.set(on, forKey: Self.incognitoRequiresUnlockKey)
        for space in incognitoSpaces {
            if on { requireUnlock(for: space) } else { space.requiresUnlock = false }
        }
        if !on { UserScriptWorld.reopen() }
    }

    /// true once `space` is open, asking the owner while it is locked, or `again` while open too
    @discardableResult
    func unlock(_ space: Space, to reason: String? = nil, again: Bool = false) async -> Bool {
        guard again || isLocked(space) else { return true }
        let isIncognito = incognitoSpaces.contains { $0 === space }
        let reason = reason ?? (isIncognito ? "open your incognito window" : "open the \u{201C}\(space.name)\u{201D} space")
        guard !OwnerUnlock.isPrompting else { return false }
        guard await OwnerUnlock.check(reason) else {
            if isLocked(space) {
                lastDeclinedID = space.id
                declinedEpoch += 1
            }
            return false
        }
        guard isLocked(space) else { return true }
        lastDeclinedID = nil
        unlocked.insert(space.id)
        UserScriptWorld.reopen()
        if lockOffElsewhere.remove(space.id) != nil {
            space.requiresUnlock = false
            BrowserWindows.shared.mainManagers.first?.scheduleSave()
        }
        for manager in BrowserWindows.shared.allManagers where manager.currentSpace === space { manager.prepareCurrentSpace() }
        BrowserWindows.shared.current?.offerHandoff()
        LiveRefresh.shared.reschedule()
        return true
    }

    private var incognitoSpaces: [Space] {
        BrowserWindows.shared.allManagers.filter { $0.kind == .incognito }.map(\.currentSpace)
    }
}

/// stands in for a locked space's page until Touch ID or the account password opens it
struct LockedSpaceView: View {
    @Environment(\.chromeInk) private var ink
    @Environment(TabManager.self) private var tabManager
    @State private var dismissedSpaceID: Space.ID?
    @State private var isPrompting = false
    @State private var unlockTask: Task<Void, Never>?
    let space: Space

    #if ARTEMIS_LAB
        static var allowAutoPromptForTesting = false
    #endif

    private static var shouldAutoPrompt: Bool {
        #if ARTEMIS_LAB
            !SelfTest.isRequested || allowAutoPromptForTesting
        #else
            true
        #endif
    }

    private var canAutoPrompt: Bool {
        Self.shouldAutoPrompt
            && NSApp.isActive
            && SpaceLock.shared.isLocked(space)
            && !OwnerUnlock.isPrompting
            && !isPrompting
            && dismissedSpaceID != space.id
            && BrowserWindows.shared.window(of: tabManager).map {
                !Lobby.isLobby($0) && $0.isKeyWindow && $0.attachedSheet == nil
            } == true
    }

    var body: some View {
        VStack(spacing: 12) {
            Button { scheduleUnlock(automatic: false) } label: {
                Image(systemName: LockedSpaceView.glyph)
                    .font(.system(size: 48, weight: .light))
                    .frame(width: 96, height: 96)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tooltip("Unlock \(space.name)")
            .accessibilityLabel("Unlock \(space.name)")
            if SpaceLock.shared.lockOffElsewhere.contains(space.id) {
                Text("Lock turned off on another device.")
                    .font(.body)
            }
        }
        .foregroundStyle(ink.opacity(0.85))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // arriving on the space or returning to its key window asks at once; a cancel waits for a click or another leave.
        // a self-test locks spaces in place under a check that always passes unless explicitly enabled
        .task(id: space.id) {
            if dismissedSpaceID != space.id { dismissedSpaceID = nil }
            await promptUnlock(automatic: true)
        }
        .onChange(of: SpaceLock.shared.relockGeneration) {
            dismissedSpaceID = nil
        }
        .onChange(of: SpaceLock.shared.declinedEpoch) {
            if SpaceLock.shared.lastDeclinedID == space.id,
                BrowserWindows.shared.window(of: tabManager)?.isKeyWindow == true
            {
                dismissedSpaceID = space.id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            scheduleUnlock(automatic: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === BrowserWindows.shared.window(of: tabManager) else { return }
            scheduleUnlock(automatic: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard !OwnerUnlock.isPrompting,
                let window = note.object as? NSWindow,
                window === BrowserWindows.shared.window(of: tabManager)
            else { return }
            dismissedSpaceID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowserWindows.didRegisterNotification)) { note in
            guard let window = note.object as? NSWindow, window === BrowserWindows.shared.window(of: tabManager) else { return }
            scheduleUnlock(automatic: true)
        }
        .onDisappear {
            unlockTask?.cancel()
            unlockTask = nil
        }
    }

    private func scheduleUnlock(automatic: Bool) {
        guard unlockTask == nil, !isPrompting, !OwnerUnlock.isPrompting else { return }
        if automatic, !canAutoPrompt { return }
        unlockTask = Task { await promptUnlock(automatic: automatic) }
    }

    private func promptUnlock(automatic: Bool) async {
        guard !Task.isCancelled else {
            unlockTask = nil
            return
        }
        if automatic {
            guard canAutoPrompt else {
                unlockTask = nil
                return
            }
        } else {
            guard !OwnerUnlock.isPrompting, !isPrompting else {
                unlockTask = nil
                return
            }
        }
        let targetID = space.id
        let generation = SpaceLock.shared.relockGeneration
        isPrompting = true
        defer {
            isPrompting = false
            unlockTask = nil
        }
        let opened = await SpaceLock.shared.unlock(space)
        if !opened, SpaceLock.shared.isLocked(space), SpaceLock.shared.relockGeneration == generation {
            dismissedSpaceID = targetID
        }
    }

    static var glyph: String { OwnerUnlock.method == "Touch ID" ? "touchid" : "lock.fill" }
}

/// the sidebar's tab list while its space is locked
struct LockedTabsNote: View {
    @Environment(\.chromeInk) private var ink
    let space: Space

    var body: some View {
        Button {
            Task { await SpaceLock.shared.unlock(space) }
        } label: {
            Label("Click to unlock", systemImage: LockedSpaceView.glyph)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.55))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
