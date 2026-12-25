// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// when incognito windows with Touch ID lock again
nonisolated enum IncognitoLockPolicy: String, CaseIterable, Identifiable {
    /// locks whenever Artemis stops being the active app
    case leaveApp
    /// locks after 15 minutes of window inactivity, or when the Mac sleeps or locks its screen
    case inactiveOrSleep

    var id: Self { self }

    var title: String {
        switch self {
        case .leaveApp: "When leaving Artemis"
        case .inactiveOrSleep: "After 15 minutes, sleep or lock"
        }
    }
}

/// which spaces asking for Touch ID are open right now — incognito windows'
/// included. Locked spaces lock whenever Artemis leaves the front; incognito
/// windows follow `incognitoLockPolicy`.
@MainActor
@Observable
final class SpaceLock {
    static let shared = SpaceLock()

    /// Settings › Privacy & Security: every incognito window asks for Touch ID once locked
    static let incognitoRequiresUnlockKey = "incognitoRequiresUnlock"
    /// Settings › Privacy & Security: when incognito windows lock again (`IncognitoLockPolicy`)
    static let incognitoLockPolicyKey = "incognitoLockPolicy"
    static let incognitoInactivityInterval: TimeInterval = 15 * 60

    var incognitoLockPolicy: IncognitoLockPolicy {
        UserDefaults.standard.string(forKey: Self.incognitoLockPolicyKey)
            .flatMap(IncognitoLockPolicy.init) ?? .leaveApp
    }

    private var unlocked: Set<UUID> = []
    /// bumped each time `relock()` runs so a dismissed lock prompt can ask again on return
    private(set) var relockGeneration = 0
    /// bumped when an active prompt is declined so the key window doesn't immediately re-ask
    private(set) var declinedEpoch = 0
    @ObservationIgnored private(set) var lastDeclinedID: Space.ID?
    /// spaces another device stopped locking: the lock comes off here at the next unlock
    var lockOffElsewhere: Set<UUID> = []
    @ObservationIgnored private var incognitoSpaceIDs: Set<UUID> = []
    @ObservationIgnored private var activeSince: [UUID: Date] = [:]
    @ObservationIgnored private var inactiveSince: [UUID: Date] = [:]
    @ObservationIgnored private var inactivityTimer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var secondsSinceInput: () -> TimeInterval = { ExtensionProxyBridge.secondsSinceInput }

    private init() {
        let sleepAndLock = OwnerUnlock.forgetOn.map { center, name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SpaceLock.shared.relock() }
            }
        }
        observers = sleepAndLock + [
            NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    guard !OwnerUnlock.isPrompting else { return }
                    SpaceLock.shared.relockOnLeaveApp()
                }
            },
            // under an owner sheet, another app with a Dock tile taking focus locks; the sheet's own agent has none
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let other = app.map { $0.activationPolicy == .regular && $0.processIdentifier != getpid() } ?? false
                MainActor.assumeIsolated {
                    if other, OwnerUnlock.isPrompting { SpaceLock.shared.relockOnLeaveApp() }
                }
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { SpaceLock.shared.applicationDidBecomeActive() }
            },
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { SpaceLock.shared.windowDidBecomeKey(window) }
            },
            NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard !OwnerUnlock.isPrompting else { return }
                    SpaceLock.shared.windowDidResignKey(window)
                }
            },
            NotificationCenter.default.addObserver(
                forName: BrowserWindows.didRegisterNotification, object: nil, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { SpaceLock.shared.windowDidRegister(window) }
            },
        ]
    }

    func registerIncognito(_ space: Space) {
        incognitoSpaceIDs.insert(space.id)
    }

    func unregisterIncognito(_ space: Space) {
        incognitoSpaceIDs.remove(space.id)
        unlocked.remove(space.id)
        activeSince.removeValue(forKey: space.id)
        inactiveSince.removeValue(forKey: space.id)
        rescheduleInactivityTimer()
    }

    func setIncognitoLockPolicy(_ policy: IncognitoLockPolicy) {
        UserDefaults.standard.set(policy.rawValue, forKey: Self.incognitoLockPolicyKey)
        syncIncognitoLockPolicy(policy)
    }

    /// locks every space again, as when the Mac sleeps, locks its screen, or relocks explicitly
    func relock() {
        relockGeneration += 1
        lastDeclinedID = nil
        let newlyLocked = unlocked
        unlocked.removeAll()
        activeSince.removeAll()
        inactiveSince.removeAll()
        inactivityTimer?.invalidate()
        inactivityTimer = nil
        finishRelock(lockedIDs: newlyLocked.isEmpty ? nil : newlyLocked)
    }

    /// locks spaces when Artemis leaves the front; incognito windows only lock here under `.leaveApp`
    func relockOnLeaveApp() {
        if incognitoLockPolicy == .leaveApp {
            relock()
            return
        }
        let current = now()
        var toLock = unlocked.filter { !isIncognito($0) }
        var cachedIdle: TimeInterval?
        let activeIncognito = unlocked.filter { isIncognito($0) && inactiveSince[$0] == nil }
        for id in activeIncognito {
            let idle: TimeInterval
            if let since = activeSince[id] {
                let inputIdle = cachedIdle ?? { let v = secondsSinceInput(); cachedIdle = v; return v }()
                idle = min(max(0, current.timeIntervalSince(since)), inputIdle)
            } else {
                idle = 0
            }
            activeSince.removeValue(forKey: id)
            if idle >= Self.incognitoInactivityInterval {
                toLock.insert(id)
            } else {
                inactiveSince[id] = current.addingTimeInterval(-idle)
            }
        }
        if !toLock.isEmpty {
            relock(spaceIDs: toLock)
        }
        rescheduleInactivityTimer(at: current)
    }

    private func relock(spaceIDs: Set<UUID>) {
        guard !spaceIDs.isEmpty else { return }
        relockGeneration += 1
        if let lastDeclinedID, spaceIDs.contains(lastDeclinedID) { self.lastDeclinedID = nil }
        unlocked.subtract(spaceIDs)
        for id in spaceIDs {
            activeSince.removeValue(forKey: id)
            inactiveSince.removeValue(forKey: id)
        }
        finishRelock(lockedIDs: spaceIDs)
    }

    private func finishRelock(lockedIDs: Set<UUID>?) {
        let player = BrowserCore.shared.miniPlayer
        if let tab = player.tab, tab.manager?.space(of: tab).map(isLocked) == true {
            player.exitIfActive(for: tab)
        }
        for manager in BrowserWindows.shared.allManagers {
            if isLocked(manager.currentSpace) { manager.closePeek() }
            if manager.easelCaptureDraft.map({ isLocked($0.space) }) == true { manager.endEaselCapture() }
            let spaces = manager.kind == .main ? manager.spaces : [manager.currentSpace]
            for space in spaces where isLocked(space) && (lockedIDs?.contains(space.id) ?? true) {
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
        if isIncognito(space.id), incognitoLockPolicy == .inactiveOrSleep {
            let current = now()
            markActivityState(for: space.id, at: current)
            rescheduleInactivityTimer(at: current)
        }
        UserScriptWorld.reopen()
        Task { await BrowserCore.shared.profile(of: space).forgetPageText(visitedIn: [space.id]) }
    }

    /// a space locked right now keeps its lock unless the owner passes the check
    func stopRequiringUnlock(for space: Space) async {
        guard await unlock(space, to: "stop locking the \u{201C}\(space.name)\u{201D} space") else { return }
        space.requiresUnlock = false
        unlocked.remove(space.id)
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
            if on {
                requireUnlock(for: space)
            } else {
                space.requiresUnlock = false
                unlocked.remove(space.id)
                activeSince.removeValue(forKey: space.id)
                inactiveSince.removeValue(forKey: space.id)
            }
        }
        if !on {
            UserScriptWorld.reopen()
            rescheduleInactivityTimer()
        }
    }

    /// true once `space` is open, asking the owner while it is locked, or `again` while open too
    @discardableResult
    func unlock(_ space: Space, to reason: String? = nil, again: Bool = false) async -> Bool {
        guard again || isLocked(space) else { return true }
        let reason = reason ?? (isIncognito(space.id) ? "open your incognito window" : "open the \u{201C}\(space.name)\u{201D} space")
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
        if isIncognito(space.id), incognitoLockPolicy == .inactiveOrSleep {
            let current = now()
            markActivityState(for: space.id, at: current)
            rescheduleInactivityTimer(at: current)
        }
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

    func sweepIncognitoInactivity(at date: Date? = nil) {
        let current = date ?? now()
        sweepIncognitoInactivity(at: current, reschedule: true)
    }

    private func sweepIncognitoInactivity(at current: Date, reschedule: Bool) {
        guard incognitoLockPolicy == .inactiveOrSleep else {
            inactivityTimer?.invalidate()
            inactivityTimer = nil
            return
        }
        var expired: Set<UUID> = []
        var cachedIdle: TimeInterval?
        for id in unlocked where isIncognito(id) {
            if let since = inactiveSince[id] {
                if current.timeIntervalSince(since) >= Self.incognitoInactivityInterval { expired.insert(id) }
            } else if let since = activeSince[id] {
                let inputIdle = cachedIdle ?? { let v = secondsSinceInput(); cachedIdle = v; return v }()
                let idle = min(max(0, current.timeIntervalSince(since)), inputIdle)
                if idle >= Self.incognitoInactivityInterval { expired.insert(id) }
            } else {
                markActivityState(for: id, at: current)
            }
        }
        if !expired.isEmpty { relock(spaceIDs: expired) }
        if reschedule { rescheduleInactivityTimer(at: current, cachedIdle: cachedIdle) }
    }

    private func syncIncognitoLockPolicy(_ policy: IncognitoLockPolicy) {
        let current = now()
        if policy == .inactiveOrSleep {
            for id in unlocked where isIncognito(id) && activeSince[id] == nil && inactiveSince[id] == nil {
                markActivityState(for: id, at: current)
            }
        } else {
            activeSince.removeAll()
            inactiveSince.removeAll()
        }
        rescheduleInactivityTimer(at: current)
    }

    private func applicationDidBecomeActive() {
        guard incognitoLockPolicy == .inactiveOrSleep else { return }
        let current = now()
        sweepIncognitoInactivity(at: current, reschedule: false)
        for id in unlocked where isIncognito(id) && isWindowActive(for: id) {
            inactiveSince.removeValue(forKey: id)
            if activeSince[id] == nil { activeSince[id] = current }
        }
        rescheduleInactivityTimer(at: current)
    }

    private func windowDidBecomeKey(_ window: NSWindow) {
        guard incognitoLockPolicy == .inactiveOrSleep,
            let manager = BrowserWindows.shared.manager(for: window),
            manager.kind == .incognito
        else { return }
        let current = now()
        sweepIncognitoInactivity(at: current, reschedule: false)
        let id = manager.currentSpace.id
        if unlocked.contains(id), NSApp.isActive {
            inactiveSince.removeValue(forKey: id)
            activeSince[id] = current
        }
        rescheduleInactivityTimer(at: current)
    }

    private func windowDidRegister(_ window: NSWindow) {
        guard window.isKeyWindow else { return }
        windowDidBecomeKey(window)
    }

    private func windowDidResignKey(_ window: NSWindow) {
        guard incognitoLockPolicy == .inactiveOrSleep,
            let manager = BrowserWindows.shared.manager(for: window),
            manager.kind == .incognito
        else { return }
        let id = manager.currentSpace.id
        guard unlocked.contains(id), inactiveSince[id] == nil else { return }
        let current = now()
        let idle = activeSince[id].map { min(max(0, current.timeIntervalSince($0)), secondsSinceInput()) } ?? 0
        activeSince.removeValue(forKey: id)
        if idle >= Self.incognitoInactivityInterval {
            relock(spaceIDs: [id])
        } else {
            inactiveSince[id] = current.addingTimeInterval(-idle)
        }
        rescheduleInactivityTimer(at: current)
    }

    private func markActivityState(for id: UUID, at current: Date) {
        if isWindowActive(for: id) {
            inactiveSince.removeValue(forKey: id)
            activeSince[id] = current
        } else {
            activeSince.removeValue(forKey: id)
            inactiveSince[id] = current
        }
    }

    private func rescheduleInactivityTimer(at date: Date? = nil, cachedIdle: TimeInterval? = nil) {
        inactivityTimer?.invalidate()
        inactivityTimer = nil
        guard incognitoLockPolicy == .inactiveOrSleep else { return }
        let current = date ?? now()
        var cachedIdle = cachedIdle
        var nextCheck: Date?
        for id in unlocked where isIncognito(id) {
            let fireAt: Date
            if let since = inactiveSince[id] {
                fireAt = since.addingTimeInterval(Self.incognitoInactivityInterval)
            } else if let since = activeSince[id] {
                let inputIdle = cachedIdle ?? { let v = secondsSinceInput(); cachedIdle = v; return v }()
                let idle = min(max(0, current.timeIntervalSince(since)), inputIdle)
                fireAt = current.addingTimeInterval(max(1, Self.incognitoInactivityInterval - idle))
            } else {
                continue
            }
            if nextCheck.map({ fireAt < $0 }) ?? true { nextCheck = fireAt }
        }
        guard let nextCheck else { return }
        let delay = max(0.1, nextCheck.timeIntervalSince(current))
        let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { SpaceLock.shared.sweepIncognitoInactivity() }
        }
        timer.tolerance = min(10, delay * 0.1)
        inactivityTimer = timer
    }

    private func isWindowActive(for spaceID: UUID) -> Bool {
        guard NSApp.isActive else { return false }
        guard let manager = BrowserWindows.shared.allManagers.first(where: { $0.kind == .incognito && $0.currentSpace.id == spaceID })
        else { return false }
        return BrowserWindows.shared.window(of: manager)?.isKeyWindow == true
    }

    private func isIncognito(_ spaceID: UUID) -> Bool {
        incognitoSpaceIDs.contains(spaceID) || incognitoSpaces.contains { $0.id == spaceID }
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
