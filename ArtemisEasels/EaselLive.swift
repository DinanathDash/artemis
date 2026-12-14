// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit

/// a picture on an easel taken again from its page on a timer
nonisolated struct EaselLive: Codable, Equatable {
    enum Failure: String, Codable { case failed, signIn }

    var source: EaselLiveSource
    /// seconds between refreshes; 0 is manual
    var every: TimeInterval
    /// when the current picture was taken
    var refreshed: Date
    var failure: Failure?

    func isStale(_ now: Date) -> Bool { every > 0 && now.timeIntervalSince(refreshed) >= every }

    var badge: String {
        switch failure {
        case .signIn: return "Sign in to refresh"
        case .failed:
            let when =
                Calendar.current.isDateInToday(refreshed)
                ? refreshed.formatted(date: .omitted, time: .shortened)
                : Date().timeIntervalSince(refreshed) < 6 * 86400
                    ? refreshed.formatted(.dateTime.weekday(.wide)) : refreshed.formatted(.dateTime.day().month())
            return "Couldn’t refresh · from \(when)"
        case nil:
            let ago = RelativeDateTimeFormatter()
            ago.unitsStyle = .short
            ago.dateTimeStyle = .named
            return "Live · \(ago.localizedString(for: min(refreshed, Date()), relativeTo: Date()))"
        }
    }
}

extension EaselDocument {
    static let maxLive = 12

    var liveCount: Int { items.filter { $0.live != nil }.count }
}
