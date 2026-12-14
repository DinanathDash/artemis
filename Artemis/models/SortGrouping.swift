// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import NaturalLanguage

/// one tab as Tidy Tabs sees it
nonisolated struct SortItem: Sendable {
    let title: String
    /// without a leading www
    let host: String
    /// the registrable domain
    var site = ""
    var path = ""
    /// what the page says it is: its description, heading and opening words
    var about = ""
}

/// a proposed folder: its name, and its tabs as indices into the items sorted
nonisolated struct SortFolder: Sendable, Equatable {
    var name: String
    var members: [Int]
}

nonisolated enum SortPlan {
    /// one tab per folder at most, indices in range, same-named folders merged, and only folders of two or more
    static func tidy(_ folders: [SortFolder], count: Int) -> [SortFolder] {
        var taken = Set<Int>()
        var out: [SortFolder] = []
        for folder in folders {
            let name = String(folder.name.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"'.:"))).prefix(32))
            let members = folder.members.filter { (0..<count).contains($0) && taken.insert($0).inserted }
            guard !name.isEmpty, !members.isEmpty else { continue }
            if let same = out.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                out[same].members += members
            } else {
                out.append(SortFolder(name: name, members: members))
            }
        }
        return out.filter { $0.members.count >= 2 }
    }

    /// the last resort: one folder per site with two or more tabs
    static func bySite(_ items: [SortItem]) -> [SortFolder] {
        tidy(items.enumerated().filter { !$0.element.site.isEmpty }.map { SortFolder(name: $0.element.site, members: [$0.offset]) }, count: items.count)
    }
}

/// groups tabs by the subjects they share, without a model
nonisolated enum SortGrouping {
    private static let titleWeight = 3.0, pathWeight = 2.0, aboutWeight = 1.0
    /// a name or a model number counts this many times a plain word
    private static let subjectBoost = 3.0
    /// a name counts at least this much wherever the page says it
    private static let subjectFloor = 2.0
    /// a word only one site uses is mostly that site's furniture
    private static let oneSiteWeight = 0.3
    /// the cosine two groups' tabs must average to merge
    static let threshold = 0.1

    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "your", "you", "our", "are", "was", "has", "have", "its", "not", "but",
        "all", "any", "can", "how", "what", "when", "which", "who", "why", "will", "more", "most", "out", "about", "into", "over",
        "than", "then", "them", "they", "their", "there", "here", "also", "just", "one", "two", "new", "best", "top", "free", "get",
        "home", "page", "www", "com", "org", "net", "html", "htm", "php", "http", "https", "index", "edit", "view", "updated",
        "official", "online", "site", "open", "sign", "log", "login", "account", "search", "min", "mins", "ago", "day", "days",
    ]
    private static let travelWords: Set<String> = ["hotel", "flight", "trip", "travel", "tourism", "vacation", "holiday", "stay", "itinerary"]

    /// the countries a path names by code after its first part, as booking.com/hotel/fr/… does
    static func countries(inPath path: String) -> String {
        path.split(separator: "/").dropFirst().filter { $0.count == 2 }
            .compactMap { code in Locale.current.localizedString(forRegionCode: code.uppercased()).flatMap { $0.count > 2 ? $0 : nil } }
            .joined(separator: " ")
    }

    private static func words(_ text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }

    private static func key(_ word: Substring) -> String? {
        var key = word.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        if key.count > 4, key.hasSuffix("s"), !key.hasSuffix("ss"), !key.hasSuffix("us"), !key.hasSuffix("is") { key.removeLast() }
        guard key.count >= 3, !stopwords.contains(key), key.contains(where: \.isLetter) else { return nil }
        return key
    }

    /// keys of the place, organisation and personal names in `text`
    private static func names(in text: String) -> (all: Set<String>, places: Set<String>) {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var all = Set<String>(), places = Set<String>()
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
            guard let tag, tag == .placeName || tag == .organizationName || tag == .personalName, let key = key(text[range]) else { return true }
            all.insert(key)
            if tag == .placeName { places.insert(key) }
            return true
        }
        return (all, places)
    }

    private struct Reading {
        var weights: [String: Double] = [:]
        var shown: [String: String] = [:]
    }

    /// a folder for each set of tabs that share a subject, biggest first, each with the words that set shares
    static func groups(_ items: [SortItem]) -> [(folder: SortFolder, shares: [String])] {
        var places = Set<String>(), subjects = Set<String>(), lowercased = Set<String>(), titled = Set<String>()
        let readings = items.map { item -> Reading in
            let found = names(in: item.title + ". " + item.about)
            places.formUnion(found.places)
            subjects.formUnion(found.all)
            let brand = Set(item.host.split(separator: ".").map { $0.lowercased() })
            var reading = Reading()
            for (text, weight) in [(item.title, titleWeight), (item.path, pathWeight), (item.about, aboutWeight)] {
                for word in words(text) {
                    guard let key = key(word), !brand.contains(key), !brand.contains(where: { $0.count > 4 && $0.contains(key) }) else { continue }
                    reading.weights[key] = max(reading.weights[key] ?? 0, weight)
                    if weight == aboutWeight {
                        if word.first?.isLowercase == true { lowercased.insert(key) }
                    } else {
                        titled.insert(key)
                    }
                    if weight != pathWeight, reading.shown[key] == nil { reading.shown[key] = String(word) }
                }
            }
            return reading
        }
        // a word some page writes in lower case is no name
        subjects.subtract(lowercased)
        places.subtract(lowercased)

        var tabsWith: [String: [Int]] = [:]
        for (index, reading) in readings.enumerated() {
            for key in reading.weights.keys { tabsWith[key, default: []].append(index) }
        }
        let count = Double(items.count)
        var worth: [String: Double] = [:]
        for (key, tabs) in tabsWith where tabs.count < items.count {
            let subject = subjects.contains(key) || key.contains(where: \.isNumber)
            guard subject || titled.contains(key) else { continue }
            let oneSite = tabs.count > 1 && Set(tabs.map { items[$0].site }).count == 1
            worth[key] = log(count / Double(tabs.count)) * (subject ? subjectBoost : 1) * (oneSite ? oneSiteWeight : 1)
        }
        let vectors = readings.map { reading -> [String: Double] in
            var vector: [String: Double] = [:]
            for (key, weight) in reading.weights {
                guard let worth = worth[key] else { continue }
                vector[key] = (subjects.contains(key) ? max(weight, subjectFloor) : weight) * worth
            }
            return unit(vector)
        }
        func unit(_ vector: [String: Double]) -> [String: Double] {
            let length = sqrt(vector.values.reduce(0) { $0 + $1 * $1 })
            return length > 0 ? vector.mapValues { $0 / length } : vector
        }

        // agglomeration on centroids, so what a group shares outweighs what each tab adds
        var clusters = items.indices.map { [$0] }
        var centres = vectors
        while true {
            var best = (score: threshold, a: -1, b: -1)
            for a in clusters.indices {
                for b in clusters.indices where b > a {
                    let score = centres[a].reduce(0) { $0 + $1.value * (centres[b][$1.key] ?? 0) }
                    if score > best.score { best = (score, a, b) }
                }
            }
            guard best.a >= 0 else { break }
            clusters[best.a] += clusters.remove(at: best.b)
            centres.remove(at: best.b)
            centres[best.a] = unit(clusters[best.a].reduce(into: [:]) { sum, tab in sum.merge(vectors[tab], uniquingKeysWith: +) })
        }

        return clusters.filter { $0.count >= 2 }.sorted { $0.count > $1.count }.map { members in
            var score: [String: Double] = [:], held: [String: Int] = [:]
            for member in members {
                for (key, value) in vectors[member] {
                    score[key, default: 0] += value
                    held[key, default: 0] += 1
                }
            }
            let brands = Set(members.flatMap { items[$0].host.split(separator: ".").map { $0.lowercased() } })
            let shared = score.filter { held[$0.key]! * 2 >= members.count && !$0.key.contains(where: \.isNumber) && !brands.contains($0.key) }
            func rank(_ key: String) -> Double { shared[key].map { $0 * Double(held[key]! * held[key]!) } ?? 0 }
            guard let top = shared.keys.max(by: { (rank($0), $1) < (rank($1), $0) }) else {
                return (SortFolder(name: items[members[0]].site, members: members.sorted()), [])
            }
            var name = members.lazy.compactMap { readings[$0].shown[top] }.first ?? top
            if name == name.lowercased() { name = name.capitalized }
            if places.contains(top), members.contains(where: { !travelWords.isDisjoint(with: readings[$0].weights.keys) }) { name += " Trip" }
            let shares = shared.keys.sorted { (rank($0), $1) > (rank($1), $0) }.prefix(4)
            return (SortFolder(name: name, members: members.sorted()), shares.map { key in members.lazy.compactMap { readings[$0].shown[key] }.first ?? key })
        }
    }
}
