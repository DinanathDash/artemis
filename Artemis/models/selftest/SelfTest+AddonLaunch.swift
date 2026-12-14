// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// the launch check of every added plug-in add-on, against one signature check of each bundle
    static func testAddonLaunchCheck() async {
        let addons = Addons.shared
        let had = Addons.added
        let plugins = Addons.ID.offered.filter { Addons.manifest[$0]?.values.contains { $0.cdhash != nil } == true }
        for id in plugins { await addons.install(id) }
        let bundles = plugins.flatMap { id in
            (Addons.manifest[id] ?? [:]).compactMap { name, entry in entry.cdhash.map { (Addons.bundle(id, name, entry), $0) } }
        }
        let once = measure(iterations: 3) { _ = bundles.allSatisfy { AddonPlugins.valid($0.0, cdhash: $0.1) } }
        var settled: Set<Addons.ID> = []
        let launch = measure(iterations: 3) { settled = Addons.settled() }
        for id in plugins where !had.contains(id) { addons.uninstall(id) }
        record(
            "perf: launch checks each added plug-in's signature once",
            !bundles.isEmpty && Set(plugins).isSubset(of: settled) && launch < once * 1.4,
            "\(bundles.count) plug-ins, one check each \(ms(once)), launch check \(ms(launch)), unloaded \(Set(plugins).subtracting(settled).map(\.rawValue))")
    }
}
#endif
