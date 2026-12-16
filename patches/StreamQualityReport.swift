//
//  StreamQualityReport.swift
//  JULL (Lume fork patch)
//
//  تقرير جودة البث: تقييم البت ريت الفعلي المقاس من المحرك أثناء التشغيل
//  مقابل دليل واضح حسب الدقة والترميز، وحفظ آخر قياس لكل قناة حتى تظهر
//  الجودة الفعلية في قائمة نسخ الجودة قبل التبديل إليها.
//
//  ما يُقاس فعلاً: الدقة والترميز والإطارات وHDR من مسار الفيديو، والبت ريت
//  اللحظي من المحرك (فيديو+صوت). ما يُستنتج: التقييم نفسه من الدليل أدناه،
//  ووسم النسخة (4K/FHD…) من اسم القناة عند المزوّد. لا رقم معروض بلا مصدر.
//

import Foundation

/// تقييم جودة البث الفعلية.
nonisolated enum StreamQualityRating: String, Codable, Equatable {
    case excellent
    case good
    case acceptable
    case weak

    var label: String {
        switch self {
        case .excellent: "ممتاز"
        case .good: "جيد"
        case .acceptable: "مقبول"
        case .weak: "بت ريت ضعيف"
        }
    }
}

/// دليل التقييم: حدود البت ريت (Mb/s) لترميز HEVC حسب الدقة،
/// وH.264 يحتاج نحو ٤٠٪ أعلى لنفس الجودة. حدود استرشادية معلنة،
/// ليست قياساً مخبرياً.
nonisolated enum StreamQualityGuide {
    /// (ممتاز، جيد، مقبول) كحدود دنيا بـ Mb/s لترميز HEVC.
    static func hevcThresholds(width: Int) -> (excellent: Double, good: Double, acceptable: Double) {
        switch width {
        case 3840...: (22, 15, 10) // 4K
        case 2560 ..< 3840: (12, 8, 5.5) // 2K / 1440p
        case 1920 ..< 2560: (5.4, 3.6, 2.4) // 1080p
        case 1280 ..< 1920: (3.3, 2.4, 1.7) // 720p
        default: (1.8, 1.2, 0.7) // 480p وأقل
        }
    }

    /// يقيّم بت ريت فعلياً مقاساً. `nil` عندما لا قياس أو لا دقة معروفة،
    /// فلا يظهر تقييم مخترع.
    static func rating(videoInfo: PlayerVideoInfo?, bitsPerSecond: Double?) -> StreamQualityRating? {
        guard let videoInfo, videoInfo.width > 0,
              let bitsPerSecond, bitsPerSecond.isFinite, bitsPerSecond > 0
        else { return nil }
        let megabits = bitsPerSecond / 1_000_000
        var thresholds = hevcThresholds(width: videoInfo.width)
        let codec = videoInfo.codec.flatMap(PlayerCodecLabel.video)
        // كفاءة الترميز: H.264 وأقدم يحتاج أعلى، وAV1 أخف من HEVC.
        var codecFactor = 1.0
        if codec == "H.264" || codec == "MPEG-2" || codec == "MPEG-4" {
            codecFactor = 1.4
        } else if codec == "AV1" {
            codecFactor = 0.75
        }
        // البث الرياضي 50/60 إطاراً يحتاج بت ريت أعلى من 25/30
        // لنفس النظافة، فالحدود ترتفع مع الإطارات باعتدال.
        let fpsFactor = videoInfo.fps >= 48 ? 1.25 : 1.0
        let factor = codecFactor * fpsFactor
        thresholds = (thresholds.excellent * factor, thresholds.good * factor, thresholds.acceptable * factor)
        if megabits >= thresholds.excellent { return .excellent }
        if megabits >= thresholds.good { return .good }
        if megabits >= thresholds.acceptable { return .acceptable }
        return .weak
    }
}

/// آخر قياس فعلي محفوظ لقناة، لعرضه في قائمة نسخ الجودة.
nonisolated struct StreamQualityMeasurement: Codable, Equatable {
    let rating: StreamQualityRating
    let megabitsPerSecond: Double
    let qualityTag: String
    let codec: String?
    let date: Date
    /// وسم النطاق الديناميكي المقاس فعلاً (HDR10/HDR10+/HLG/DV)، أو nil
    /// لقناة SDR أو قياس قديم قبل وجود الحقل. يقرأه اختيار المحرك الذكي
    /// ليقدّم AVPlayer لقناة ثبت أنها HDR في تشغيل سابق.
    var dynamicRangeLabel: String?

    /// سطر مختصر: «فعلي 7.9 Mb/s · ممتاز»، مع عمر القياس إن قدم
    /// حتى لا يُقرأ قياس قديم كأنه حالي.
    var summary: String {
        let rate = megabitsPerSecond.formatted(.number.precision(.fractionLength(1)))
        let base = "فعلي \(rate) Mb/s · \(rating.label)"
        let ageDays = Int(Date().timeIntervalSince(date) / 86_400)
        return ageDays >= 1 ? "\(base) · قبل \(ageDays) يوم" : base
    }
}

/// حفظ آخر قياس لكل قناة على الجهاز فقط، بسقف عدد يراعي حد UserDefaults
/// على tvOS. الكتابة مخنوقة زمنياً حتى لا تُكتب كل ثانية أثناء التشغيل.
nonisolated enum StreamQualityStore {
    private static let key = "jull.streamQuality.v1"
    private static let cap = 300
    private static let minWriteInterval: TimeInterval = 20
    /// متوسط متحرك أسي لكل قناة أثناء الجلسة: عيّنة لحظية واحدة
    /// (بداية تشغيل أو مشهد هادئ في VBR) لا تصنع تقييماً.
    private static let emaLock = NSLock()
    private nonisolated(unsafe) static var emaByChannel: [String: Double] = [:]

    private static func smoothed(channelID: String, bitsPerSecond: Double) -> Double {
        emaLock.lock()
        defer { emaLock.unlock() }
        let previous = emaByChannel[channelID]
        let value = previous.map { $0 * 0.8 + bitsPerSecond * 0.2 } ?? bitsPerSecond
        if emaByChannel.count > 64, previous == nil {
            emaByChannel.removeAll()
        }
        emaByChannel[channelID] = value
        return value
    }

    static func measurement(forChannelID id: String) -> StreamQualityMeasurement? {
        load()[id]
    }

    static func record(channelID: String, videoInfo: PlayerVideoInfo?, bitsPerSecond: Double?) {
        guard let videoInfo,
              let rawBitsPerSecond = bitsPerSecond, rawBitsPerSecond > 0
        else { return }
        let bitsPerSecond = smoothed(channelID: channelID, bitsPerSecond: rawBitsPerSecond)
        guard let rating = StreamQualityGuide.rating(videoInfo: videoInfo, bitsPerSecond: bitsPerSecond)
        else { return }
        var all = load()
        let now = Date()
        if let existing = all[channelID],
           existing.rating == rating,
           now.timeIntervalSince(existing.date) < minWriteInterval {
            return
        }
        all[channelID] = StreamQualityMeasurement(
            rating: rating,
            megabitsPerSecond: bitsPerSecond / 1_000_000,
            qualityTag: videoInfo.qualityTag,
            codec: videoInfo.codec.flatMap(PlayerCodecLabel.video),
            date: now,
            dynamicRangeLabel: videoInfo.dynamicRange?.label
        )
        if all.count > cap {
            let excess = all.count - cap
            for stale in all.sorted(by: { $0.value.date < $1.value.date }).prefix(excess) {
                all.removeValue(forKey: stale.key)
            }
        }
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func load() -> [String: StreamQualityMeasurement] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: StreamQualityMeasurement].self, from: data)
        else { return [:] }
        return decoded
    }
}
