// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

#if ARTEMIS_COVERAGE
    @_silgen_name("__llvm_profile_set_filename") private func llvmProfileSetFilename(_ name: UnsafePointer<CChar>)
    @_silgen_name("__llvm_profile_write_file") private func llvmProfileWriteFile() -> Int32
    @_silgen_name("__llvm_profile_reset_counters") private func llvmProfileResetCounters()
#endif

/// a plug-in's image keeps its own counters, so this file compiles into each and the app calls this in every one
@_cdecl("artemisCoverageWrite") func artemisCoverageWrite(_ slice: UnsafePointer<CChar>) { Coverage.write(String(cString: slice)) }

/// Coverage builds (`PERF_COVERAGE=1 tools/perflab.sh`) slice their counters by self-test group or bench loop.
enum Coverage {
    /// empty in the app, "+<module>" in a plug-in
    private static let image = #fileID.hasPrefix("Artemis/") ? "" : "+" + #fileID.prefix { $0 != "/" }

    /// Writes this image's counters since the last write to `$ARTEMIS_COVERAGE_DIR/<slice><image>.profraw`, then
    /// zeroes them. True when it wrote a slice.
    @discardableResult static func write(_ slice: String) -> Bool {
        #if ARTEMIS_COVERAGE
            guard let dir = ProcessInfo.processInfo.environment["ARTEMIS_COVERAGE_DIR"] else { return false }
            // the runtime keeps the pointer, not a copy
            llvmProfileSetFilename(strdup("\(dir)/\(slice)\(image).profraw"))
            _ = llvmProfileWriteFile()
            llvmProfileResetCounters()
            // the exit-time write lands here, outside every slice
            llvmProfileSetFilename(strdup("\(dir)/_rest\(image).profraw"))
            return true
        #else
            return false
        #endif
    }
}
#endif
