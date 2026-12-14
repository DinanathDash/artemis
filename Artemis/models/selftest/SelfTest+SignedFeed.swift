// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import Sparkle

extension SelfTest {
    /// `ARTEMIS_FEED_SITE` serves signed.xml, unsigned.xml and tampered.xml, each offering build 999999 (tools/signed-feed-lab.sh)
    static func testSignedFeed() async {
        guard let site = ProcessInfo.processInfo.environment["ARTEMIS_FEED_SITE"].flatMap(URL.init(string:))
        else { return record("signed feed: a lab with its feeds served", false) }
        let probe = FeedProbe()
        probe.feed = site.appending(path: "signed.xml")
        let updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: probe)
        updater.automaticallyChecksForUpdates = false
        updater.automaticallyDownloadsUpdates = false
        do { try updater.start() } catch { return record("signed feed: the updater starts", false, "\(error)") }
        var seen: [String: String] = [:]
        for name in ["signed", "unsigned", "tampered"] {
            probe.feed = site.appending(path: "\(name).xml")
            seen[name] = await probe.check(updater)
        }
        let refused = "\(SUError.appcastParseError.rawValue)"
        if Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true {
            record(
                "signed feed: the app takes a feed signed with its key and refuses one unsigned or changed after signing",
                seen["signed"] == "found" && seen["unsigned"] == refused && seen["tampered"] == refused, "\(seen)")
        } else {
            record(
                "signed feed: a build without the requirement reads a feed signed, unsigned or changed after signing",
                seen.values.allSatisfy { $0 == "found" } && seen.count == 3, "\(seen)")
        }
    }
}

/// one check at a time: "found", else the Sparkle error code the check ended with
@MainActor private final class FeedProbe: NSObject {
    var feed: URL?
    private var found = false
    private var done: CheckedContinuation<String, Never>?

    func check(_ updater: SPUUpdater) async -> String {
        found = false
        return await withCheckedContinuation { done = $0; updater.checkForUpdateInformation() }
    }
}

extension FeedProbe: @preconcurrency SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { feed?.absoluteString }
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { found = true }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        done?.resume(returning: found ? "found" : (error as NSError?).map { "\($0.code)" } ?? "none")
        done = nil
    }
}
#endif
