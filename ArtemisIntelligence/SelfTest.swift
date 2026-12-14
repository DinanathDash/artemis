// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import ArtemisKit
import Foundation

enum SelfTest {
    static var sink: @MainActor (String, Bool, String) -> Void = { _, _, _ in }
    static var note: @MainActor (String) -> Void = { _ in }

    static func record(_ name: String, _ ok: Bool, _ detail: String = "") { sink(name, ok, detail) }
}

extension IntelligenceAddon: IntelligenceSelfTests {
    func attemptTidyTitle(pageTitle: String, host: String, context: String?, isFrontPage: Bool) async -> (raw: String?, accepted: String?, rejection: String?) {
        let attempt = await Intelligence.shared.attemptTidyTitle(pageTitle: pageTitle, host: host, context: context, isFrontPage: isFrontPage)
        return (attempt.raw, attempt.accepted, attempt.rejection)
    }

    func lastFailure() async -> String? { await Intelligence.shared.lastFailure }

    func selfTest(
        _ group: String, input: [String: String], record: @escaping @MainActor @Sendable (String, Bool, String) -> Void,
        note: @escaping @MainActor @Sendable (String) -> Void
    ) async {
        SelfTest.sink = record
        SelfTest.note = note
        record(
            "intelligence: the add-on's switches are stored under the keys the app's settings write",
            Intelligence.featureKeys == IntelligenceKeys.all && Intelligence.engineKey("x") == IntelligenceKeys.engine("x"), "")
        switch group {
        case "intelligence": await SelfTest.testIntelligence(context: input["context"].flatMap { $0.isEmpty ? nil : $0 })
        case "engines": await SelfTest.testEngines()
        default: record("intelligence: the add-on has tests named \(group)", false, "")
        }
    }
}
#endif
