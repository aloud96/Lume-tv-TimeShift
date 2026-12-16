//
//  JULLPerf.swift
//  JULL
//
//  Arabic search normalization plus lightweight on-device timing for the
//  three numbers that decide the next performance step: cold launch,
//  search latency, and opening a large category. Timings go to the
//  Performance log category (and therefore the diagnostic journal) and
//  emit a signpost event; nothing is shown in the interface.
//

import Foundation
import OSLog

// MARK: - Arabic search normalization

/// Folds the Arabic spellings a viewer types interchangeably onto one form,
/// so searching "الاهلي" finds "الأهلي" and "مدرسه" finds "مدرسة".
///
/// Stored on each catalog row as `normalizedName` at import/update time and
/// backfilled for existing rows by `CatalogIndexBackfill`; the query is
/// folded with the same function in `SearchFetching`. The SQL backfill
/// mirrors this mapping with `replace()` chains — keep the two in step.
nonisolated enum ArabicSearchNormalizer {
    static func normalize(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "أ", "إ", "آ", "ٱ":
                result.append("ا")
            case "ة":
                result.append("ه")
            case "ى":
                result.append("ي")
            // Diacritics (tanwin, harakat, shadda, sukun, superscript alef)
            // and tatweel carry no search meaning.
            case "\u{064B}" ... "\u{0652}", "\u{0670}", "\u{0640}":
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result.lowercased()
    }
}

// MARK: - On-device timing

/// `CFAbsoluteTimeGetCurrent` stamps plus one log line per measurement.
/// Deliberately tiny: three call sites, no persistence of its own — the
/// diagnostic journal already keeps the lines for the exported report.
nonisolated enum JULLPerf {
    /// Stamped at the very start of `LumeApp.init`; the first
    /// `MainTabView` appearance logs the cold-launch duration once.
    nonisolated(unsafe) static var launchStartedAt: CFAbsoluteTime = 0
    nonisolated(unsafe) private static var launchLogged = false

    static func markLaunchStart() {
        if launchStartedAt == 0 {
            launchStartedAt = CFAbsoluteTimeGetCurrent()
        }
    }

    static func logColdLaunchOnce() {
        guard !launchLogged, launchStartedAt != 0 else { return }
        launchLogged = true
        log("cold launch to first tab", signpost: .jullColdLaunch, since: launchStartedAt)
    }

    static func log(_ label: String, signpost: PerfSignpost, since start: CFAbsoluteTime, detail: String = "") {
        let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        Perf.event(signpost)
        if detail.isEmpty {
            Logger.performance.notice("JULLPerf \(label): \(milliseconds, format: .fixed(precision: 1)) ms")
        } else {
            Logger.performance.notice("JULLPerf \(label): \(milliseconds, format: .fixed(precision: 1)) ms (\(detail))")
        }
    }
}
