//
//  JULLSmartEngine.swift
//  JULL (Lume fork patch)
//
//  اختيار ذكي لمحرك التشغيل للقنوات المباشرة: قناة يُعرف قبل التشغيل أنها
//  HDR أو Dolby Atmos تبدأ بـAVPlayer حتى لا يضيع HDR وAtmos، وبقية قنوات
//  IPTV تبدأ بـVLCKit لأوسع توافق. إذا فشل المحرك الأول ينتقل المشغّل لبقية
//  أولوية عبدالرحمن كما هي، فالقاعدة تعيد ترتيب البداية فقط ولا تلغي اختياره.
//
//  حدود الكشف قبل التشغيل (لا اختراع قدرات): لا نعرف HDR/Atmos يقيناً إلا من
//  قياس سابق محفوظ لهذه القناة (HDR مقاس فعلاً) أو من اسم القناة عند المزوّد
//  (وسم HDR/Atmos في الاسم). قناة HDR بلا وسم وبلا قياس سابق تبدأ بـVLCKit
//  كالمعتاد، وبعد أول تشغيل يُحفظ قياسها فتبدأ بـAVPlayer في المرات التالية.
//  رابط HLS (.m3u8) وحده لا يقدّم AVPlayer: أغلب قنوات IPTV العادية HLS،
//  وتقديمه لها يضحي بتوافق VLCKit دون مكسب. HLS يهم فقط مع إشارة HDR/Atmos،
//  وحينها AVPlayer أولاً أصلاً. رابط بامتداد لا يفتحه AVPlayer (mkv/avi…)
//  يبقى على أولوية المستخدم حتى لو حمل الاسم وسم HDR.
//

import Foundation

nonisolated enum JULLSmartEngine {
    /// مفتاح الإيقاف من الإعدادات. مفعّل افتراضياً بطلب عبدالرحمن.
    static let enabledKey = "jull.smartEngine.enabled"
    static let enabledDefault = true

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? enabledDefault
    }

    /// ترتيب المحركات لهذا البث: قاعدة ذكية للبث المباشر فقط، وبقية
    /// المحركات تبقى بترتيب أولوية المستخدم بعد المحرك المقدَّم.
    /// اختيار المستخدم اليدوي لأولويته لا يُمسّ في الإعدادات؛ هذه إعادة
    /// ترتيب لحظية لبداية هذا البث وحده، وسلسلة الاحتياط تتبعها.
    static func order(base: [PlayerEngineKind], media: PlayableMedia) -> [PlayerEngineKind] {
        guard isEnabled, media.isLive, base.count > 1 else { return base }
        let preferred: PlayerEngineKind = prefersAVPlayer(media: media) ? .avPlayer : .vlcKit
        guard base.contains(preferred), base.first != preferred else { return base }
        return [preferred] + base.filter { $0 != preferred }
    }

    /// هل توجد إشارة HDR/Atmos معروفة قبل التشغيل لهذه القناة؟
    static func prefersAVPlayer(media: PlayableMedia) -> Bool {
        // امتداد لا يفتحه AVPlayer أصلاً: لا نقدّمه ليضيع وقتاً ثم يفشل.
        let ext = media.url.pathExtension.lowercased()
        if ["mkv", "avi", "wmv", "flv", "mpg", "mpeg"].contains(ext) { return false }
        // قياس سابق فعلي لهذه القناة: HDR مقاس من مسار الفيديو نفسه.
        if case let .live(channelID) = media.contentRef,
           let measured = StreamQualityStore.measurement(forChannelID: channelID),
           measured.dynamicRangeLabel != nil {
            return true
        }
        // وسم المزوّد في اسم القناة.
        return titleSignalsHDRorAtmos(media.title)
    }

    /// وسوم HDR/Atmos في اسم القناة، بمطابقة كلمات كاملة حتى لا يلتقط
    /// «HDR» داخل كلمة أخرى. الاسم إشارة مزوّد لا قياس، وقد يكذب؛
    /// عندها يفشل AVPlayer وينتقل المشغّل للاحتياط كالمعتاد.
    static func titleSignalsHDRorAtmos(_ title: String) -> Bool {
        let tokens = title.uppercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let signals: Set<String> = ["HDR", "HDR10", "HLG", "ATMOS"]
        if tokens.contains(where: { signals.contains($0) }) { return true }
        // «Dolby Vision» إشارة HDR، أما «Dolby» وحدها فقد تعني صوت 5.1 عادياً.
        if tokens.contains("DOLBY"), tokens.contains("VISION") { return true }
        // «4K» وحدها ليست HDR، فلا تُحسب إشارة.
        return false
    }
}
