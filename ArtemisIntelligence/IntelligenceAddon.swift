// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import Foundation

@_cdecl("artemisAddon") public func artemisAddon() -> AnyClass { IntelligenceAddon.self }

final class IntelligenceAddon: ArtemisAddon, IntelligenceService {
    /// set for as long as the add-on runs
    nonisolated(unsafe) static var host: IntelligenceHost!

    override func start(_ host: AddonHost) {
        Self.host = host.intelligence
        Intelligence.adoptSwitches()
    }

    var isReady: Bool { Intelligence.isReady }
    var readinessNote: String { Intelligence.readiness.explanation }
    func refreshReadiness() { Intelligence.refreshReadiness() }
    func canRun(_ key: String, inPrivate: Bool) -> Bool { Intelligence.canRun(key, inPrivate: inPrivate) }
    var secretsAsked: Int { Intelligence.secretsAsked }
    func asksForSummary(_ question: String) -> Bool { Intelligence.asksForSummary(question) }
    func needsLiveData(_ question: String) -> Bool { Intelligence.needsLiveData(question) }
    func looksLikeInjection(title: String, context: String?) -> Bool { Intelligence.looksLikeInjection(title: title, context: context) }
    func titleCore(_ title: String) -> String { Intelligence.titleCore(title) }

    func tidyTitle(pageTitle: String, host: String, context: String?, isFrontPage: Bool) async -> String? {
        await Intelligence.shared.tidyTitle(pageTitle: pageTitle, host: host, context: context, isFrontPage: isFrontPage)
    }

    func answer(question: String, pageText: String, actions: [String]?) async -> String? {
        await Intelligence.shared.answer(question: question, pageText: pageText, actions: actions)
    }

    func standalone(question: String, pageText: String?) async -> String {
        await Intelligence.shared.standalone(question: question, pageText: pageText)
    }

    func recall(question: String) async -> String? {
        if case .known(let answer) = await Intelligence.shared.recall(question: question) { answer } else { nil }
    }

    func recallPicks(question: String, hits: [(title: String, url: URL, visited: Date, why: String)]) async -> [(index: Int, why: String)]? {
        await Intelligence.shared.recallPicks(question: question, hits: hits)
    }

    func iconIdeas(for text: String) async -> [String]? { await Intelligence.shared.iconIdeas(for: text) }
    func settingTerms(for question: String) async -> [String]? { await Intelligence.shared.settingTerms(for: question) }

    func routingRule(from request: String, spaces: [String]) async -> RouteDraft? {
        await Intelligence.shared.routingRule(from: request, spaces: spaces).map {
            RouteDraft(
                pattern: $0.pattern, spaceName: $0.spaceName, examples: $0.examples, counterExamples: $0.counterExamples,
                problem: $0.problem, revised: $0.revised)
        }
    }

    func secrets(among lines: [(text: String, line: String)]) async -> [Bool]? { await Intelligence.shared.secrets(among: lines) }
    func folderName(shares: [String], titles: [String]) async -> String? { await Intelligence.shared.folderName(shares: shares, titles: titles) }
    func prewarmSorting() async { await Intelligence.shared.prewarmSorting() }
    func prewarmChores() async { await Intelligence.shared.prewarmChores() }
    func reset() async { await Intelligence.shared.reset() }
}

// what the files shared with the app's other builds name from outside themselves, answered by the host

nonisolated func debugLog(_ message: String) { IntelligenceAddon.host.log(message) }

nonisolated enum Keychain {
    static var owner: String { IntelligenceAddon.host.keychainOwner }
    static func secret(_ service: String, _ account: String) -> Data? { IntelligenceAddon.host.secret(service, account) }
    static func put(_ service: String, _ account: String, _ data: Data) { IntelligenceAddon.host.putSecret(service, account, data) }
    static func delete(_ service: String, _ account: String) { IntelligenceAddon.host.deleteSecret(service, account) }
}

nonisolated struct RoutingRule {
    var pattern: String
    var spaceID: UUID

    func matches(_ url: URL) -> Bool { IntelligenceAddon.host.rule(pattern, matches: url) }
}

nonisolated struct RoutingProposal {
    var pattern: String
    var spaceName: String
    var examples: [String] = []
    var counterExamples: [String] = []
    var problem: String?
    var revised = false
}
