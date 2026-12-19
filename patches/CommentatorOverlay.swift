//
//  CommentatorOverlay.swift
//  JULL (based on Lume, AGPL-3.0)
//
//  ميزة المعلّق: أثناء تشغيل قناة مباشرة (صورة)، تشغيل قناة ثانية
//  كمصدر صوت فقط (معلّق عربي) بمشغّل VLC مستقل، مع خفض صوت
//  القناة الأصلية (صوت الملعب) وضبط فرق التوقيت يدوياً.
//
//  إعادة بناء: تضمين قسم المصادر الصوتية الخارجية في إصدار IPA.
//  إعادة بناء بعد فشل البناء 34 لعدم توفر Runner من GitHub (لا خطأ كود).
//  تصميم Apple الأصلي باختيار عبدالرحمن: واجهة Apple TV ومشغّل Apple النظيف.
//  استوديو مزامنة في النصف السفلي لا يخفي المباراة، بقنوات عربية
//  سريعة وعدّادات إيقاف صادقة وإيقاف صورة، من فيديو Arena Live.

import AVFoundation
import Observation
import SwiftData
import SwiftUI
import VLCKit

#if canImport(UIKit)
    import UIKit

    /// جسر رسم صورة المعلّق: VLC يركّب سطح العرض داخل هذه الـ view
    /// الصغيرة (نافذة PiP مصغّرة داخل المشغّل). نفس نمط
    /// `VLCPlayerCoordinator` في المشروع، بدون PiP النظامي.
    final class CommentatorVideoDrawable: NSObject, VLCDrawable {
        weak var hostView: UIView? {
            didSet {
                // قد يسلّم VLC سطحه قبل أن تُنشأ النافذة المصغّرة
                // في SwiftUI؛ ركّبه فور توفرها.
                if let pendingView {
                    attach(pendingView)
                }
            }
        }

        private var pendingView: UIView?

        func addSubview(_ view: UIView) {
            pendingView = view
            attach(view)
        }

        private func attach(_ view: UIView) {
            guard let hostView else { return }
            view.frame = hostView.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            hostView.addSubview(view)
        }

        func bounds() -> CGRect {
            hostView?.bounds ?? .zero
        }
    }

    /// سطح عرض صورة قناة المعلّق داخل النافذة المصغّرة.
    struct CommentatorVideoSurface: UIViewRepresentable {
        let drawable: CommentatorVideoDrawable

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .black
            drawable.hostView = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            drawable.hostView = view
        }

        static func dismantleUIView(_ view: UIView, coordinator: ()) {
            // السطح يُفكّ من جهة المشغّل عند إيقاف المعلّق أو
            // إخفاء الصورة؛ هنا لا شيء إضافي.
        }
    }
#endif

/// مشغّل صوت المعلّق المستقل. يعمل بجانب محرك المشغّل الرئيسي
/// دون التدخل فيه؛ الصوت فقط عبر VLCKit (يدعم TS الخام الذي
/// لا يشغّله AVPlayer).
@MainActor
@Observable
final class CommentatorController: NSObject, VLCMediaPlayerDelegate {
    private(set) var channelName: String?
    private(set) var offsetSeconds: Double = 0
    private(set) var isPlaying = false
    /// إظهار صورة قناة المعلّق في نافذة مصغّرة (PiP داخل المشغّل)
    /// لضبط المزامنة بالعين. الافتراضي صوت فقط توفيراً للمعالج.
    private(set) var showVideo = UserDefaults.standard.bool(forKey: "jull.commentator.pipVisible.v1")
    /// سطح الصورة مُركّب ومفكوك الترميز: الإخفاء/الإظهار بعدها
    /// تغيير رؤية فقط، بلا إعادة تشغيل وبلا تصفير فرق التوقيت.
    private(set) var videoArmed = false
    /// حجم نافذة PiP وركنها، محفوظان على الجهاز.
    private(set) var pipSizeIndex = UserDefaults.standard.integer(forKey: "jull.commentator.pipSize.v1")
    private(set) var pipCornerIndex = UserDefaults.standard.integer(forKey: "jull.commentator.pipCorner.v1")
    /// مستوى صوت المعلّق نفسه (0...100)، يُطبَّق فوراً على مشغّله.
    private(set) var volumePercent = 100
    /// ثوانٍ متبقية حتى يعود صوت المعلّق من إيقاف المزامنة.
    /// عدّاد صادق محسوب من موعد فعلي، لا رقم اسمي.
    private(set) var pauseRemaining: Double = 0
    /// حالة صادقة للمعلّق: يعمل / يعيد الاتصال / متوقف للمزامنة.
    /// لا يموت بصمت أبداً: أي سقوط يظهر هنا ويُعاد الاتصال تلقائياً.
    private(set) var statusText = ""
    private(set) var reconnectAttempt = 0
    /// الفرق المقاس فعلياً: مجموع مدد الإيقاف الحقيقية المقاسة
    /// بالساعة، لا الرقم الاسمي المطلوب.
    private(set) var measuredDelaySeconds: Double = 0
    /// تشخيص صادق لآخر فشل: رمز HTTP وطريقة التشغيل المجربة،
    /// يظهر في الاستوديو بدل رسالة عامة.
    private(set) var diagnosticText = ""
    @ObservationIgnored private var playStrategy = 0
    /// مشغّل صوت المعلّق باختيار عبدالرحمن: VLCKit افتراضياً لأوسع
    /// توافق مع بث MPEG-TS، أو AVPlayer للروابط التي يفتحها
    /// (HLS/MP3/AAC) مع رجوع تلقائي لـVLCKit عند فشله. محفوظ.
    private(set) var audioEngineRaw = UserDefaults.standard.string(forKey: "jull.commentator.audioEngine.v1") ?? "vlc"
    @ObservationIgnored private var avAudioPlayer: AVPlayer?

    @ObservationIgnored private let player = VLCMediaPlayer()
    #if canImport(UIKit)
        @ObservationIgnored let videoDrawable = CommentatorVideoDrawable()
    #endif
    @ObservationIgnored private var currentURL: URL?
    private(set) var isExternalSource = false
    @ObservationIgnored private var fallbackURL: URL?
    /// الرابط الأصلي للمصدر الخارجي قبل أي تبديل مسار، حتى
    /// تُبنى مسارات بديلة (اسم آخر/IP) من الأصل لا من البديل.
    @ObservationIgnored private var externalBaseURL: URL?
    @ObservationIgnored private var delayTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var watchdogTask: Task<Void, Never>?
    @ObservationIgnored private var pauseStartedAt: Date?
    @ObservationIgnored private var silentSince: Date?
    /// إيقافنا نحن عند تبديل الوسائط يصل كـ`.stopped` متأخراً؛
    /// بدونه كان يُحسب سقوطاً فيعيد الاتصال ضد نفسه بلا نهاية
    /// (نفس حارس `isReloading` في مشغّل الصورة الرئيسي).
    @ObservationIgnored private var isReloading = false
    @ObservationIgnored private var playStartedAt: Date?
    @ObservationIgnored private var hasPlayedOnce = false
    @ObservationIgnored private var silenceTask: Task<Void, Never>?

    override init() {
        super.init()
        player.delegate = self
    }

    // MARK: VLCMediaPlayerDelegate — honest state + reconnect

    nonisolated func mediaPlayerStateChanged(_ state: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            switch state {
            case .playing:
                self.isReloading = false
                self.hasPlayedOnce = true
                self.isPlaying = true
                self.reconnectAttempt = 0
                self.silentSince = nil
                if self.pauseRemaining <= 0 { self.statusText = "المعلّق يعمل" }
                self.player.audio?.volume = Int32(self.volumePercent)
                self.player.audio?.isMuted = self.volumePercent == 0
            case .opening:
                self.isReloading = false
                if self.pauseRemaining <= 0 { self.statusText = "جاري الاتصال بالمعلّق…" }
            case .error, .stopped:
                guard !self.isReloading else { return }
                if self.pauseRemaining <= 0 {
                    self.isPlaying = false
                    self.scheduleReconnect()
                }
            case .paused:
                if self.pauseRemaining <= 0 { self.statusText = "المعلّق متوقف مؤقتاً" }
            default:
                break
            }
        }
    }

    /// إعادة اتصال بتراجع متدرج، مع إعادة تطبيق فرق التوقيت
    /// المحفوظ حتى لا تضيع المزامنة بعد السقوط.
    private func scheduleReconnect() {
        guard isActive, currentURL != nil, watchdogTask == nil else { return }
        reconnectAttempt += 1
        let backoff = min(pow(2.0, Double(reconnectAttempt - 1)), 15)
        statusText = reconnectAttempt >= 5
            ? "تعذر تشغيل مصدر المعلّق بعد \(reconnectAttempt) محاولات — حدّث الرابط أو جرّب مصدراً آخر، وما زلت أحاول"
            : "انقطع المعلّق، إعادة اتصال خلال \(Int(backoff)) ث (محاولة \(reconnectAttempt))"
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(backoff))
            guard let self, !Task.isCancelled, self.isActive,
                  let url = self.currentURL else { return }
            self.watchdogTask = nil
            self.statusText = "جاري إعادة اتصال المعلّق…"
            var nextURL = url
            if self.isExternalSource {
                // مسارات بديلة حقيقية لا تكرار: https ثم http ثم
                // اسم مضيف آخر ثم IP مباشرة (بلا DNS ولا SNI) —
                // حجب النطاق عند المزود أو DNS المنزلي لا يوقفها
                // كلها. كل مسار مختبر: يرد 206 من خادم Anis.
                self.playStrategy = min(self.reconnectAttempt, 3)
                let base = self.externalBaseURL ?? url
                let candidates = await Self.externalCandidates(base: base)
                let index = min(self.reconnectAttempt, candidates.count - 1)
                nextURL = candidates[index]
                self.fallbackURL = url
                self.currentURL = nextURL
                // لا فحص قبل التشغيل: توكن Anis يسمح باتصال واحد
                // فقط (مثبت: أثناء بث مفتوح يرد 401/403، وبعد
                // تحريره 206)، ففحصنا كان يحجز الجلسة ويرفض
                // VLCKit نفسه. ننتظر تحرير الجلسة السابقة ثم
                // نشغّل المسار التالي مباشرة.
                self.diagnosticText = "تشخيص: أجرّب مسار \(nextURL.host ?? "") مباشرة بلا فحص يحجز جلسة التوكن الواحدة"
                try? await Task.sleep(for: .seconds(2))
                guard self.isActive else { return }
            }
            self.play(url: nextURL)
            if self.offsetSeconds > 0 {
                self.scheduleResume(after: self.offsetSeconds)
            }
            self.startSilenceWatchdog()
        }
    }

    /// فحص ترويسة فقط من نفس الجهاز، مع رمز خطأ الشبكة
    /// الحقيقي (DNS ‎-1003، رفض اتصال ‎-1004، مهلة ‎-1001،
    /// TLS ‎-1200) بدل «لا رد» العامة التي تخفي العلة.
    private static func probeDetailed(_ url: URL) async -> (code: Int?, errorCode: Int?) {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        request.setValue("VLC/3.0.20 LibVLC/3.0.20", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 4
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            func finish(_ code: Int?, _ errorCode: Int?) {
                lock.lock(); defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: (code, errorCode))
            }
            let task = URLSession.shared.dataTask(with: request) { _, response, error in
                finish((response as? HTTPURLResponse)?.statusCode,
                       (error as? URLError)?.code.rawValue)
            }
            task.resume()
            Task {
                try? await Task.sleep(for: .seconds(1))
                if task.response != nil {
                    let code = (task.response as? HTTPURLResponse)?.statusCode
                    task.cancel()
                    finish(code, nil)
                }
            }
        }
    }

    /// مسارات بديلة للمصدر الخارجي عند حجب النطاق شبكياً:
    /// الأصل https/http، ثم الاسم البديل المعروف لخادم Anis
    /// (radio ↔ cdn، SNI مختلف وشهادة صالحة)، ثم IP الخادم
    /// مباشرة عبر DNS-over-HTTPS من داخل التطبيق (بلا DNS
    /// المنزلي وبلا SNI، وnginx يخدم البث بالمسار والتوكن).
    /// كلها مختبرة وترد 206 video/MP2T.
    private static func externalCandidates(base: URL) async -> [URL] {
        var list: [URL] = []
        func add(scheme: String?, host: String?) {
            guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
            else { return }
            if let scheme { parts.scheme = scheme }
            if let host { parts.host = host }
            if let url = parts.url, !list.contains(url) { list.append(url) }
        }
        add(scheme: "https", host: nil)
        add(scheme: "http", host: nil)
        if let host = base.host?.lowercased() {
            if host == "radio.anisfm.vip" {
                add(scheme: "https", host: "cdn.anisfm.vip")
                add(scheme: "http", host: "cdn.anisfm.vip")
            } else if host == "cdn.anisfm.vip" {
                add(scheme: "https", host: "radio.anisfm.vip")
                add(scheme: "http", host: "radio.anisfm.vip")
            }
            if let ip = await resolveViaDoH(host: host) {
                add(scheme: "http", host: ip)
            }
        }
        return list.isEmpty ? [base] : list
    }

    /// حل اسم المضيف عبر DNS-over-HTTPS، يتجاوز DNS المنزلي
    /// أو مزوداً يحجب النطاق، ليصل التطبيق إلى IP الخادم.
    private static func resolveViaDoH(host: String) async -> String? {
        // لا حاجة إن كان المضيف IP أصلاً.
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return nil }
        var components = URLComponents(string: "https://cloudflare-dns.com/dns-query")
        components?.queryItems = [
            URLQueryItem(name: "name", value: host),
            URLQueryItem(name: "type", value: "A"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = json["Answer"] as? [[String: Any]]
        else { return nil }
        // type 1 = A؛ تجاهل CNAME (5) وخذ أول IPv4.
        for answer in answers where (answer["type"] as? Int) == 1 {
            if let ip = answer["data"] as? String,
               ip.allSatisfy({ $0.isNumber || $0 == "." }) {
                return ip
            }
        }
        return nil
    }

    /// حارس صمت: إن بقي المشغّل بلا تشغيل فعلي أكثر من ٦ ثوانٍ
    /// خارج إيقاف المزامنة، يُعامل كسقوط ويُعاد الاتصال.
    private func startSilenceWatchdog() {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            while let self, self.isActive, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard self.isActive else { return }
                if self.engineIsPlaying || self.pauseRemaining > 0 {
                    self.silentSince = nil
                    if self.engineIsPlaying, self.pauseRemaining <= 0 {
                        self.hasPlayedOnce = true
                        if self.reconnectAttempt != 0 { self.reconnectAttempt = 0 }
                        // كتابة نفس القيمة كل ثانيتين كانت تعيد رسم
                        // عمود المعلّق كله فيعلّق النزول بالريموت.
                        if self.statusText != "المعلّق يعمل" { self.statusText = "المعلّق يعمل" }
                    }
                } else if let since = self.silentSince {
                    // بدء بث TS صوتي قد يحتاج فحصاً وتخزيناً أطول
                    // من ٦ ثوانٍ؛ قتلُه مبكراً كان يمنع الصوت أبداً.
                    // مهلة بدء ٢٠ ثانية، وبعد أول تشغيل ٨ ثوانٍ.
                    let limit: Double = self.hasPlayedOnce ? 15 : 20
                    let started = self.playStartedAt ?? since
                    if Date().timeIntervalSince(since) > limit,
                       Date().timeIntervalSince(started) > limit,
                       self.watchdogTask == nil {
                        self.silentSince = nil
                        self.scheduleReconnect()
                    }
                } else {
                    self.silentSince = Date()
                }
            }
        }
    }

    var isActive: Bool {
        channelName != nil
    }

    func start(name: String, url: URL, initialOffset: Double = 0, external: Bool = false) {
        delayTask?.cancel()
        channelName = name
        currentURL = url
        externalBaseURL = external ? url : nil
        isExternalSource = external
        // فرق عبدالرحمن المقاس نحو دقيقتين (صورة اشتراكه متأخرة)،
        // فحد المزامنة ±300 ثانية لا ±20. إيقاف قراءة FoX 90 ثانية
        // ثم الاستئناف أعاد صوتاً متصلاً من نقطة الإيقاف (مختبر).
        offsetSeconds = min(max(initialOffset, -300), 300)
        playStrategy = 0
        hasPlayedOnce = false
        diagnosticText = ""
        // مصدر خارجي صوتي فقط: لا PiP ولا فك ترميز صورة وهمية،
        // فتسليح الصورة له كان يعلّق VLCKit ويظهر نافذة سوداء.
        videoArmed = external ? false : showVideo
        fallbackURL = nil
        measuredDelaySeconds = 0
        reconnectAttempt = 0
        statusText = "جاري الاتصال بالمعلّق…"
        if external {
            // تشغيل مباشر بلا أي فحص قبلي: توكن Anis جلسة واحدة
            // فقط، وفحص الترويسة كان يحجزها فيرد الخادم 403 على
            // VLCKit (مثبت تجريبياً). https أولاً، وعند الفشل
            // يدوّر حارس الصمت على بقية المسارات.
            let playURL = ExternalAudioStore.httpsVariant(of: url) ?? url
            currentURL = playURL
            diagnosticText = "تشخيص: تشغيل مباشر عبر \(playURL.host ?? "") بلا فحص يحجز جلسة التوكن"
            play(url: playURL)
            startSilenceWatchdog()
            if offsetSeconds > 0 {
                scheduleResume(after: offsetSeconds)
            }
            return
        }
        play(url: url)
        startSilenceWatchdog()
        // استعادة فرق توقيت محفوظ: التأخير الموجب يُطبَّق بإيقاف
        // مؤقت بنفس المدة، والسالب تقريبي من حافة البث المباشر.
        if offsetSeconds > 0 {
            scheduleResume(after: offsetSeconds)
        }
    }

    /// إيقاف المعلّق مدة معلومة ثم استئنافه، مع عدّاد تنازلي
    /// حي يراه عبدالرحمن في الاستوديو وشارة PiP.
    private func scheduleResume(after seconds: Double) {
        if pauseStartedAt == nil { pauseStartedAt = Date() }
        statusText = "المعلّق متوقف للمزامنة"
        pauseEngine()
        isPlaying = false
        let deadline = Date().addingTimeInterval(seconds)
        pauseRemaining = seconds
        delayTask?.cancel()
        delayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.isActive else { return }
            self.pauseRemaining = 0
            if let started = self.pauseStartedAt {
                self.measuredDelaySeconds += Date().timeIntervalSince(started)
                self.pauseStartedAt = nil
            }
            self.statusText = "المعلّق يعمل"
            self.resumeEngine()
            self.isPlaying = true
        }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let remaining = deadline.timeIntervalSinceNow
                self.pauseRemaining = max(0, remaining)
                if remaining <= 0 { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func clearPauseCountdown() {
        pauseStartedAt = nil
        delayTask?.cancel()
        countdownTask?.cancel()
        pauseRemaining = 0
    }

    /// تعديل الفرق المسجل دون لمس التشغيل، عند إيقاف الصورة
    /// الرئيسية: الصورة تتأخر فالمعلّق يتقدم نسبياً بنفس المدة.
    func adjustOffset(by delta: Double) {
        offsetSeconds = min(max(offsetSeconds + delta, -300), 300)
    }

    /// تسليح صورة المعلّق للاستوديو فقط، دون تغيير تفضيل PiP
    /// المحفوظ: الإظهار داخل الاستوديو والإخفاء خارجه يتبعان
    /// التفضيل، وفرق التوقيت محفوظ عند أول تسليح.
    func armVideoForStudio() {
        guard isActive, !isExternalSource, !videoArmed, let currentURL else { return }
        videoArmed = true
        let remaining = pauseRemaining
        play(url: currentURL)
        if remaining > 0 {
            scheduleResume(after: remaining)
        }
    }

    var activeURL: URL? { currentURL }

    func setVolume(percent: Int) {
        volumePercent = min(max(percent, 0), 100)
        player.audio?.volume = Int32(volumePercent)
        player.audio?.isMuted = volumePercent == 0
        avAudioPlayer?.volume = Float(volumePercent) / 100
        avAudioPlayer?.isMuted = volumePercent == 0
    }

    /// اختيار مشغّل الصوت: يُحفظ وينعكس فوراً بإعادة تشغيل
    /// المصدر الخارجي الحالي بالمشغّل الجديد.
    func setAudioEngine(_ raw: String) {
        audioEngineRaw = raw
        UserDefaults.standard.set(raw, forKey: "jull.commentator.audioEngine.v1")
        if isActive, isExternalSource, let currentURL {
            playStrategy = 0
            reconnectAttempt = 0
            diagnosticText = ""
            play(url: currentURL)
            startSilenceWatchdog()
        }
    }

    private var engineIsPlaying: Bool {
        if let avAudioPlayer {
            return avAudioPlayer.timeControlStatus == .playing
        }
        return player.isPlaying
    }

    private func pauseEngine() {
        player.pause()
        avAudioPlayer?.pause()
    }

    private func resumeEngine() {
        if avAudioPlayer != nil {
            avAudioPlayer?.play()
        } else {
            player.play()
        }
    }

    func stop() {
        isReloading = true
        silenceTask?.cancel()
        watchdogTask?.cancel()
        watchdogTask = nil
        statusText = ""
        reconnectAttempt = 0
        clearPauseCountdown()
        player.stop()
        avAudioPlayer?.pause()
        avAudioPlayer = nil
        player.drawable = nil
        channelName = nil
        currentURL = nil
        offsetSeconds = 0
        isPlaying = false
        videoArmed = false
    }

    /// تبديل صورة المعلّق. خيار `:no-video` يُضبط على الوسائط،
    /// فالتبديل يعيد تشغيل القناة من حافة البث المباشر ويصفّر
    /// فرق التوقيت — اضبط المزامنة بعد إظهار الصورة.
    func setShowVideo(_ show: Bool) {
        guard !isExternalSource, show != showVideo else { return }
        showVideo = show
        UserDefaults.standard.set(show, forKey: "jull.commentator.pipVisible.v1")
        // أول تفعيل فقط يعيد التشغيل لفك ترميز الصورة، مع إعادة
        // تطبيق فرق التوقيت الحالي بدل تصفيره. بعدها الإخفاء
        // والإظهار رؤية فقط والسطح يبقى مُركّباً.
        if show, !videoArmed, isActive, let currentURL {
            videoArmed = true
            let remaining = pauseRemaining
            play(url: currentURL)
            if remaining > 0 {
                scheduleResume(after: remaining)
            }
        }
    }

    func cyclePipSize() {
        pipSizeIndex = (pipSizeIndex + 1) % 3
        UserDefaults.standard.set(pipSizeIndex, forKey: "jull.commentator.pipSize.v1")
    }

    func cyclePipCorner() {
        pipCornerIndex = (pipCornerIndex + 1) % 4
        UserDefaults.standard.set(pipCornerIndex, forKey: "jull.commentator.pipCorner.v1")
    }

    /// ضبط فرق التوقيت: قيمة موجبة تؤخّر صوت المعلّق (إيقاف مؤقت
    /// بنفس المدة)، وقيمة سالبة تعيد تشغيله من حافة البث المباشر
    /// فيتقدّم على الصورة. تقريبي بطبيعة البث المباشر، ويُضبط
    /// بالتجربة مثل تطبيق JULL الأصلي.
    func shift(by delta: Double) {
        guard isActive else { return }
        offsetSeconds = min(max(offsetSeconds + delta, -300), 300)
        if delta > 0 {
            // ضغطة ثانية أثناء الإيقاف تُضاف للمدة المتبقية فعلاً،
            // لا تستبدلها، فيطابق العدّاد ما سيحدث.
            scheduleResume(after: pauseRemaining + delta)
        } else if let currentURL {
            clearPauseCountdown()
            play(url: currentURL)
        }
    }

    func resync() {
        offsetSeconds = 0
        clearPauseCountdown()
        if let currentURL {
            play(url: currentURL)
        }
    }

    private func play(url: URL) {
        isReloading = true
        playStartedAt = Date()
        silentSince = nil
        #if os(iOS) || os(tvOS)
            // جلسة صوت نشطة قبل بدء VLCKit الثاني، حتى لا يبدأ
            // بلا مخرج صوت بجانب محرك الصورة. نحفظ خيارات الخلط
            // الحالية كما ضبطها محرك الصورة: تمرير [] هنا كان
            // يصفّرها عند كل فتح لمصدر المعلّق.
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback, options: session.categoryOptions)
            try? session.setActive(true, options: [])
        #endif
        player.stop()
        avAudioPlayer?.pause()
        avAudioPlayer = nil
        // مشغّل الصوت المختار AVPlayer: للمصدر الخارجي الصوتي فقط،
        // وأول محاولة فقط؛ إن لم يبدأ رجع حارس الصمت لـVLCKit
        // تلقائياً (الاستراتيجية التالية) مع تشخيص صادق.
        if isExternalSource, audioEngineRaw == "avplayer", playStrategy == 0 {
            let item = AVPlayerItem(url: url)
            let av = AVPlayer(playerItem: item)
            av.volume = Float(volumePercent) / 100
            av.isMuted = volumePercent == 0
            avAudioPlayer = av
            av.play()
            isPlaying = true
            statusText = "جاري الاتصال بالمعلّق عبر AVPlayer…"
            return
        }
        if isExternalSource, audioEngineRaw == "avplayer", playStrategy >= 1 {
            diagnosticText = "تشخيص: AVPlayer لم يبدأ هذا الرابط، رجعت لـVLCKit تلقائياً"
        }
        let media = VLCMedia(url: url)
        #if canImport(UIKit)
            if videoArmed, !isExternalSource {
                player.drawable = videoDrawable
            } else {
                player.drawable = nil
                media.addOption(":no-video")
            }
        #else
            media.addOption(":no-video")
        #endif
        if isExternalSource {
            // Anis/FoX بث MPEG-TS صوتي بلا امتداد: صوت فقط صراحة،
            // بلا ترجمة ولا مسار صورة ينتظره المشغّل. عند تكرار
            // الفشل تُدوَّر الطريقة: بلا demux قسري، ثم كاش أوسع.
            media.addOption(":no-spu")
            // لا demux قسري ولا ساعة قسرية: فحص libvlc التلقائي
            // لبث MPEG-TS الصوتي هو المسار المجرّب، وفرضه كان
            // يعلّق البدء على tvOS.
        }
        // كاش أوسع (10 ثوانٍ) يمنح الإيقاف المؤقت للمزامنة هامشاً
        // أثبت، وجهاز عبدالرحمن 128GB يتحمله بسهولة.
        // المصادر الخارجية (Anis/FoX) روابط صوتية بتوكن: كاش أقصر
        // لبدء أسرع قبل انتهاء التوكن، واتصال مستمر وتعريف مشغّل
        // VLC نفسه الذي ينجح به فحص الرابط، حتى لا ينجح الاختبار
        // ويفشل التشغيل بمسار مختلف.
        // تدوير حقيقي عند تكرار الفشل، لا نفس الطريقة باسم جديد:
        // ١ بدء سريع، ٢ تبديل https/http، ٣ كاش أوسع مع إعادة
        // اتصال، ٤ demux MPEG-TS صريح كملاذ أخير.
        let cacheMs = isExternalSource ? (playStrategy >= 2 ? 8000 : 4000) : 10000
        media.addOption(":network-caching=\(cacheMs)")
        media.addOption(":live-caching=\(cacheMs)")
        // إعادة اتصال HTTP داخل الجلسة نفسها: انقطاع لحظي في
        // الشبكة لا يقتل الصوت ولا يفتح جلسة توكن ثانية متوازية.
        media.addOption(":http-reconnect=1")
        if isExternalSource, playStrategy >= 3 {
            media.addOption(":demux=ts")
        }
        media.addOption(":http-user-agent=VLC/3.0.20 LibVLC/3.0.20")
        player.media = media
        player.audio?.volume = Int32(volumePercent)
        player.audio?.isMuted = volumePercent == 0
        player.play()
        isPlaying = true
    }
}

/// ذاكرة المعلّق: آخر قنوات صوتية استُخدمت مع فرق توقيت كل
/// واحدة ومستوى صوت الملعب، محفوظة في UserDefaults لتُستعاد
/// بضغطة واحدة في المباراة القادمة.
struct CommentatorMemoryEntry: Codable, Identifiable {
    var name: String
    var urlString: String
    var offsetSeconds: Double
    var stadiumLevel: Float
    var commentatorVolume: Int?
    /// مصدر خارجي صوتي (Anis) لا قناة صورة: بدونه كان الاستئناف
    /// من «أخيراً» يعامله كقناة فيسلّح صورة سوداء ويعلّق الصوت.
    var isExternal: Bool?
    var id: String { urlString }
    var url: URL? { URL(string: urlString) }
}

enum CommentatorMemory {
    private static let key = "jull.commentator.recents.v1"
    private static let autoKey = "jull.commentator.autoResume.v1"

    static var recents: [CommentatorMemoryEntry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([CommentatorMemoryEntry].self, from: data)
            else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.prefix(6))) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    static var autoResume: Bool {
        get { UserDefaults.standard.bool(forKey: autoKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoKey) }
    }

    static func remember(name: String, url: URL, offset: Double, stadium: Float, commentatorVolume: Int = 100, isExternal: Bool = false) {
        var list = recents.filter { $0.urlString != url.absoluteString }
        list.insert(
            CommentatorMemoryEntry(
                name: name, urlString: url.absoluteString,
                offsetSeconds: offset, stadiumLevel: stadium,
                commentatorVolume: commentatorVolume,
                isExternal: isExternal
            ),
            at: 0
        )
        recents = list
    }

    static func entry(for url: URL) -> CommentatorMemoryEntry? {
        recents.first { $0.urlString == url.absoluteString }
    }

    /// ذاكرة إزاحة لكل زوج (قناة صورة + مصدر معلّق): نفس المعلّق
    /// مع قناة صورة أخرى قد يحتاج فرقاً مختلفاً تماماً.
    private static let pairKey = "jull.commentator.pairOffsets.v1"

    static func pairOffset(picture: String, url: URL) -> Double? {
        guard !picture.isEmpty,
              let dict = UserDefaults.standard.dictionary(forKey: pairKey) as? [String: Double]
        else { return nil }
        return dict[picture + "|" + url.absoluteString]
    }

    static func rememberPair(picture: String, url: URL, offset: Double) {
        guard !picture.isEmpty else { return }
        var dict = UserDefaults.standard.dictionary(forKey: pairKey) as? [String: Double] ?? [:]
        dict[picture + "|" + url.absoluteString] = offset
        if dict.count > 200 { dict = Dictionary(uniqueKeysWithValues: Array(dict.prefix(200))) }
        UserDefaults.standard.set(dict, forKey: pairKey)
    }
}

/// مصدر صوتي خارجي يزوّده المستخدم بنفسه (رابط مولّد من خدمته،
/// أو ملف cfg/M3U يلصق نصه، أو رابط توكن من حسابه). التطبيق
/// يستورد فقط ما يلصقه المستخدم؛ لا يولّد روابط ولا يتجاوز حماية.
struct ExternalAudioSource: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var urlString: String
    var url: URL? { ExternalAudioStore.normalizedURL(urlString) }
}

enum ExternalAudioStore {
    /// تنظيف الرابط: إزالة # والترقيم الأخير من النسخ، والتحقق من
    /// اكتماله (مضيف ومسار) حتى لا يُحفظ رابط ناقص يفشل بصمت.
    static func normalizedURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, "#.,;)\"'>".contains(last) { text.removeLast() }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, host.contains("."),
              url.path.count > 1 || url.query != nil
        else { return nil }
        return url
    }

    static func httpsVariant(of url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        parts.scheme = "https"
        if parts.port == 80 { parts.port = nil }
        return parts.url
    }

    private static let key = "jull.commentator.externalSources.v1"

    static var sources: [ExternalAudioSource] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([ExternalAudioSource].self, from: data)
            else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.prefix(100))) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    /// تحليل نص ملصق: رابط واحد، أو M3U (#EXTINF + رابط)،
    /// أو cfg (أسطر مفتاح=قيمة فيها روابط). يُرجع مصادر جاهزة
    /// بأسماء مستخرجة، بحد أقصى 50 مصدراً في الاستيراد الواحد.
    static func parse(_ text: String, fallbackName: String) -> [ExternalAudioSource] {
        var found: [ExternalAudioSource] = []
        var pendingName: String?
        let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>]+"#)

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF") {
                if let comma = line.lastIndex(of: ",") {
                    pendingName = String(line[line.index(after: comma)...])
                        .trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            // أسطر cfg مثل name=... أو title=...
            let lower = line.lowercased()
            if lower.hasPrefix("name=") || lower.hasPrefix("title=") {
                if let eq = line.firstIndex(of: "=") {
                    pendingName = String(line[line.index(after: eq)...])
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                }
                continue
            }
            guard let urlRegex,
                  let match = urlRegex.firstMatch(
                      in: line, range: NSRange(line.startIndex..., in: line)),
                  let range = Range(match.range, in: line)
            else { continue }
            let rawURL = String(line[range])
            guard let normalized = normalizedURL(rawURL) else { continue }
            let urlString = normalized.absoluteString
            if found.contains(where: { $0.urlString == urlString }) { continue }
            let name: String
            if let pendingName, !pendingName.isEmpty {
                name = pendingName
            } else if !fallbackName.isEmpty, found.isEmpty {
                name = fallbackName
            } else {
                name = URL(string: urlString)?.host ?? "مصدر صوتي"
            }
            found.append(ExternalAudioSource(name: name, urlString: urlString))
            pendingName = nil
            if found.count >= 50 { break }
        }
        return found
    }
}

/// ثيم قائمة المعلّق الذي اختاره عبدالرحمن: «عمود يسار بلون
/// المباراة الحي» — أخضر ملعب عميق حي يهدأ إلى أسود مزرقّ،
/// لمسة ليمونية للمؤشرات والمختار، وتركيز أبيض واضح يكبر
/// بهدوء. تعتيمات ثابتة بلا blur حي فوق فيديو 4K HDR حتى
/// لا يثقل التنقل ولا يشتّت أثناء المزامنة.
private enum JULLAppleStyle {
    /// ليموني حي للمؤشرات فقط، لا لتلوين البطاقات كلها.
    static let accent = Color(.sRGB, red: 163 / 255, green: 230 / 255, blue: 53 / 255)
    /// أخضر ملعب عميق في الأعلى إلى أسود مزرقّ في الأسفل.
    static let panelTop = Color(.sRGB, red: 6 / 255, green: 61 / 255, blue: 38 / 255, opacity: 0.97)
    static let panelBottom = Color(.sRGB, red: 3 / 255, green: 18 / 255, blue: 20 / 255, opacity: 0.97)
    static let chipFill = Color.white.opacity(0.10)
    static let chipBorder = Color.white.opacity(0.10)
    /// المختار ليموني هادئ يليق بأجواء المباراة.
    static let selectedFill = Color(.sRGB, red: 101 / 255, green: 163 / 255, blue: 13 / 255, opacity: 0.55)
}

/// نمط أزرار لوحة المعلّق بأسلوب Apple: بطاقة رمادية ناعمة
/// بزوايا مستديرة، وعند التركيز خلفية بيضاء ونص داكن مقروء
/// دائماً وتكبير هادئ مع ظل خفيف مثل بطاقات Apple TV.
private struct CommentatorFocusButtonStyle: ButtonStyle {
    var selected: Bool = false
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                isFocused ? Color.white : (selected ? JULLAppleStyle.selectedFill : JULLAppleStyle.chipFill),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white : (selected ? Color.white.opacity(0.45) : JULLAppleStyle.chipBorder),
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(isFocused ? 0.35 : 0), radius: 12, y: 6)
            .scaleEffect(isFocused ? 1.02 : 1.0)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// حالة واجهة المعلّق المشتركة مع المشغّل: الزر لا يظهر إلا مع
/// شريط تحكم المشغّل نفسه، واللوحة مودال يعطّل المشغّل خلفها
/// حتى لا تتسرب ضغطات الريموت لتصفح القنوات.
@Observable
final class CommentatorChromeState {
    static let shared = CommentatorChromeState()
    /// اللوحة مفتوحة: المشغّل خلفها معطّل تركيزاً وضغطات.
    var panelOpen = false
    /// معلّق يعمل الآن: شارة على أيقونة المعلّق في صف التحكم.
    var commentatorActive = false
    /// يزيد عند ضغط أيقونة المعلّق في صف تحكم المشغّل الأصلي.
    var openPanelToken = 0
    private init() {}
}

/// زر المعلّق ولوحة اختياره وضبطه، تظهر فوق المشغّل في البث
/// المباشر على tvOS.
struct CommentatorOverlay: View {
    /// معرّف قناة الصورة الحالية لذاكرة إزاحة الزوج.
    var pictureKey: String = ""
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerVolumeStore.self) private var playerVolume: PlayerVolumeStore?

    @State private var controller = CommentatorController()
    @State private var showPanel = false
    @State private var searchText = ""
    @State private var results: [LiveStream] = []
    @State private var stadiumLevel: Float = 0.15
    /// كتم صوت قناة الصورة (معلّق الفيديو) مع بقاء صوت مصدر
    /// المعلّق، محفوظ على الجهاز.
    @State private var pictureMuted = UserDefaults.standard.bool(forKey: "jull.commentator.pictureMuted.v1")
    @State private var smartEngineOn = JULLSmartEngine.isEnabled
    @State private var pictureEngineRaw = CommentatorOverlay.currentPictureEngineRaw
    @State private var stadiumBeforeMute: Float = 0.15
    @State private var levelBeforeCommentator: Float?
    @State private var recents: [CommentatorMemoryEntry] = CommentatorMemory.recents
    @State private var autoResume = CommentatorMemory.autoResume
    @State private var externalSources: [ExternalAudioSource] = ExternalAudioStore.sources
    @State private var newSourceName = ""
    @State private var newSourceText = ""
    @State private var editingSourceID: UUID?
    @State private var importMessage: String?
    @State private var quickChannels: [LiveStream] = []
    @State private var quickLoaded = false
    @State private var picturePauseRemaining: Double = 0
    @State private var picturePauseTask: Task<Void, Never>?
    @State private var picturePauseMessage: String?
    /// مزامنة ذكية بحدث: لحظة سماع الحدث في المعلّق ولحظة رؤيته
    /// في الصورة، والفرق بينهما يُطبَّق تلقائياً. بصمة صوت تلقائية
    /// كاملة تحتاج التقاط PCM من محركي الصورة والمعلّق، وVLCKit
    /// لا يعرضه، واتصال تحليل ثانٍ يحجز جلسة توكن Anis الواحدة
    /// ويزاحم اشتراك الصورة، فعلامة الحدث هي المسار الصادق على
    /// الجهاز بلا سحابة وبلا تغيير المشغّل وبلا جلسة إضافية.
    @State private var eventMarkCommentator: Date?
    @State private var eventMarkPicture: Date?
    @State private var smartSyncMessage: String?
    @State private var showSearchField = false
    @State private var searchTotal = 0
    @State private var searchLimit = 30
    @State private var showBrowse = false
    @State private var browseCategories: [Category] = []
    @State private var selectedCategory: Category?
    @State private var categoryChannels: [LiveStream] = []
    @State private var categoryTotal = 0
    @State private var categoryLimit = 30
    @State private var showSourceForm = false
    @State private var categoryWindow = 40
    @State private var externalWindow = 15
    @State private var confirmDeleteAllExternal = false
    private enum PanelFocus: Hashable { case close, firstSync, firstQuick, firstRecent, firstChannel }
    @FocusState private var panelFocus: PanelFocus?
    @State private var chrome = CommentatorChromeState.shared

    // أعمدة شبكات الاستوديو: أضيق على الآيفون حتى تبقى الأزرار
    // كاملة داخل عمود المعلّق، وأوسع على Apple TV.
    #if os(iOS)
        private let engineGridCount = 2
        private let offsetGridCount = 3
        private let presetGridCount = 2
        private let bottomGridCount = 1
        private let rowIconWidth: CGFloat = 56
        private let rowIconHeight: CGFloat = 42
        private let rowPadding: CGFloat = 12
    #else
        private let engineGridCount = 3
        private let offsetGridCount = 5
        private let presetGridCount = 4
        private let bottomGridCount = 3
        private let rowIconWidth: CGFloat = 88
        private let rowIconHeight: CGFloat = 56
        private let rowPadding: CGFloat = 22
    #endif


    /// اسم نظيف للعرض فقط: يحذف بادئات المزوّد مثل ### وF: وTR|
    /// دون لمس الاسم الأصلي في قاعدة البيانات أو البحث أو الذاكرة.
    private static var cleanNameCache: [String: String] = [:]

    private func cleanDisplayName(_ raw: String) -> String {
        // تعبيرات نمطية لكل صف في كل رسم كانت تثقل النزول؛
        // النتيجة ثابتة للاسم نفسه فتُحفظ.
        if let cached = Self.cleanNameCache[raw] { return cached }
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "#", with: " ")
        // بادئات قصيرة متكررة مثل F: أو TR| أو AR -
        name = name.trimmingCharacters(in: .whitespaces)
        while let range = name.range(of: #"^[A-Za-z]{1,3}\s*[:|\-]\s*"#, options: .regularExpression) {
            name.removeSubrange(range)
            name = name.trimmingCharacters(in: .whitespaces)
        }
        name = name.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " |-_•"))
        let cleaned = name.isEmpty ? raw : name
        if Self.cleanNameCache.count > 2000 { Self.cleanNameCache.removeAll() }
        Self.cleanNameCache[raw] = cleaned
        return cleaned
    }

    /// عنوان قسم بهوية JULL: أيقونة في بلاطة هادئة وعنوان وشرح قصير.
    private func sectionHeader(_ title: String, _ subtitle: String, systemImage: String) -> some View {
        #if os(iOS)
            let tile: CGFloat = 40
        #else
            let tile: CGFloat = 52
        #endif
        return HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.headline).bold()
                .frame(width: tile, height: tile)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).bold()
                    .lineLimit(2).minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// منزلق صوت بصري مع زري ناقص/زائد واضحين للريموت، بلا تداخل.
    /// على الآيفون صفان (عنوان ونسبة، ثم ناقص ومنزلق وزائد) حتى
    /// لا يفيض الصف عن عمود المعلّق الضيق.
    private func volumeRow(title: String, systemImage: String, percent: Int,
                           minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        let bar = GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                Capsule().fill(Color.white.opacity(0.9))
                    .frame(width: geo.size.width * CGFloat(min(max(percent, 0), 100)) / 100)
            }
        }
        .frame(height: 10)
        #if os(iOS)
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label(title, systemImage: systemImage)
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Text("\(percent)٪")
                        .font(.headline).monospacedDigit().lineLimit(1)
                }
                HStack(spacing: 12) {
                    Button { minus() } label: {
                        Image(systemName: "minus").font(.headline).bold()
                            .frame(width: 52, height: 44)
                    }
                    .buttonStyle(CommentatorFocusButtonStyle())
                    bar
                    Button { plus() } label: {
                        Image(systemName: "plus").font(.headline).bold()
                            .frame(width: 52, height: 44)
                    }
                    .buttonStyle(CommentatorFocusButtonStyle())
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous)))
        #else
            return AnyView(HStack(spacing: 18) {
                Label(title, systemImage: systemImage)
                    .font(.headline).lineLimit(1)
                    .frame(width: 230, alignment: .leading)
                Button { minus() } label: {
                    Image(systemName: "minus").font(.headline).bold()
                        .frame(width: 64, height: 52)
                }
                .buttonStyle(CommentatorFocusButtonStyle())
                bar
                Button { plus() } label: {
                    Image(systemName: "plus").font(.headline).bold()
                        .frame(width: 64, height: 52)
                }
                .buttonStyle(CommentatorFocusButtonStyle())
                Text("\(percent)٪")
                    .font(.headline).monospacedDigit().lineLimit(1)
                    .frame(width: 76, alignment: .trailing)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous)))
        #endif
    }

    private func syncButton(_ title: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .buttonStyle(CommentatorFocusButtonStyle(selected: selected))
    }

    var body: some View {
        // زر المعلّق أسفل الشاشة ضمن منطقة التحكم، لا مقترحاً في الأعلى:
        // يختاره عبدالرحمن متى أراد بالريموت.
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .allowsHitTesting(false)

            if showPanel {
                #if os(iOS)
                    // مثل Apple TV تماماً بطلب عبدالرحمن: عمود جانبي
                    // عمودي في الجهة اليسرى والبث ظاهر بجانبه، لا
                    // لوحة سفلية. الاتجاه مثبّت يساراً وداخل القائمة
                    // يبقى عربياً RTL.
                    GeometryReader { geo in
                        HStack(spacing: 0) {
                            // عرض يترك البث ظاهراً بجانبه في العمودي
                            // والأفقي، ولا يتجاوز الشاشة أبداً.
                            panel(width: min(360, max(280, geo.size.width * 0.86)))
                                .environment(\.layoutDirection, .rightToLeft)
                            Spacer(minLength: 0)
                        }
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.leading, 12)
                        .padding(.vertical, 12)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                #else
                    // قائمة جانبية عمودية في الجهة اليسرى تحديداً
                    // بطلب عبدالرحمن، والبث شغال وظاهر بجانبها ليرى
                    // ويزامن. الاتجاه مثبّت يساراً مهما كانت لغة
                    // الجهاز، وداخل القائمة يبقى عربياً RTL.
                    HStack(spacing: 0) {
                        panel(width: 700)
                            .environment(\.layoutDirection, .rightToLeft)
                        Spacer(minLength: 0)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, 36)
                    .padding(.vertical, 36)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                #endif
            }
            // على الآيفون زر المعلّق داخل شريط تحكم المشغّل السفلي
            // نفسه مثل Apple TV: يختفي مع الشريط ويظهر منه، لا
            // ثابتاً فوق البث. الضغط يرفع openPanelToken فيفتح هنا.
        }
        #if canImport(UIKit)
            .overlay(alignment: showPanel ? .topLeading : pipAlignment) {
                if controller.isActive, controller.videoArmed, !controller.isExternalSource {
                    VStack(alignment: .leading, spacing: 8) {
                        CommentatorVideoSurface(drawable: controller.videoDrawable)
                            .frame(width: pipWidth, height: pipWidth * 9 / 16)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(.white.opacity(0.35), lineWidth: 2)
                            )
                        Label(
                            controller.pauseRemaining > 0
                                ? "المعلّق متوقف للمزامنة: يعود خلال \(String(format: "%.1f", controller.pauseRemaining)) ث"
                                : "المعلّق: \(controller.channelName ?? "")  •  فرق \(String(format: "%+.2f", controller.offsetSeconds)) ث\(showPanel ? "  •  قارن ساعة المباراة هنا مع الصورة الرئيسية" : "")",
                            systemImage: "pip"
                        )
                        .font(.callout).bold()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.65), in: Capsule())
                        .overlay { Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1) }
                    }
                    .padding(44)
                    .opacity(controller.showVideo || showPanel ? 1 : 0)
                    .allowsHitTesting(false)
                }
            }
        #endif
        .onAppear {
            // كتم محفوظ من جلسة سابقة ينعكس فوراً على صوت الصورة،
            // لا يبقى اسماً في الزر والصوت مسموع.
            if pictureMuted {
                stadiumBeforeMute = stadiumLevel > 0 ? stadiumLevel : 0.15
                stadiumLevel = 0
                playerVolume?.setLevel(0)
            }
            recents = CommentatorMemory.recents
            if autoResume, !controller.isActive, let last = recents.first {
                pickRecent(last)
                showPanel = false
            }
        }
        .onChange(of: showPanel) { _, open in
            chrome.panelOpen = open
        }
        .onChange(of: chrome.openPanelToken) { _, _ in
            controller.armVideoForStudio()
            showPanel = true
            // فتح العمود أولاً ثم الجلب: مسح مكتبة ضخمة قبل العرض
            // كان يعلّق الفتح والنزول معاً.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard showPanel else { return }
                loadResults()
                loadQuickChannels()
            }
        }
        .onChange(of: controller.channelName) { _, name in
            if name != nil, showPanel {
                controller.armVideoForStudio()
                panelFocus = .firstSync
            }
        }
        .onChange(of: controller.isActive) { _, active in
            chrome.commentatorActive = active
        }
        .onDisappear {
            cancelPicturePause(resume: true)
            chrome.panelOpen = false
            chrome.commentatorActive = false
            saveCurrentToMemory()
            controller.stop()
            restoreStadiumVolume()
        }
    }

    private var pipWidth: CGFloat {
        #if os(iOS)
            [200, 260, 320][min(max(controller.pipSizeIndex, 0), 2)]
        #else
            [360, 480, 640][min(max(controller.pipSizeIndex, 0), 2)]
        #endif
    }

    private var pipAlignment: Alignment {
        [.bottomLeading, .bottomTrailing, .topTrailing, .topLeading][min(max(controller.pipCornerIndex, 0), 3)]
    }

    // MARK: - اللوحة

    private func panel(width: CGFloat) -> some View {
        #if os(iOS)
            let inset: CGFloat = 16
        #else
            let inset: CGFloat = 32
        #endif
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Label("استوديو مزامنة المعلّق", systemImage: "waveform")
                    .font(.title3).bold()
                    .lineLimit(2).minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("إغلاق") { showPanel = false }
                    .font(.headline).lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .buttonStyle(CommentatorFocusButtonStyle())
                    .focused($panelFocus, equals: .close)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 36) {
                        if controller.isActive {
                            activeSection
                        }
                        enginesSection
                        if !recents.isEmpty {
                            recentsSection
                        }
                        if !quickChannels.isEmpty {
                            quickSection
                        }
                        searchSection
                        browseSection
                        stadiumSection
                        externalSection
                    }
                    .padding(.vertical, 4)
                    // عرض المحتوى مثبّت داخل العمود: أوسع صف لا
                    // يوسّع العمود ولا يفيض عن حدوده يميناً ويساراً.
                    .frame(width: width - inset * 2, alignment: .leading)
                    .id("studioTop")
                }
                .onChange(of: controller.channelName) { _, name in
                    if name != nil {
                        withAnimation { proxy.scrollTo("studioTop", anchor: .top) }
                    }
                }
            }
        }
        .padding(inset)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .clipped()
        .background(
            LinearGradient(
                colors: [JULLAppleStyle.panelTop, JULLAppleStyle.panelBottom],
                startPoint: .top, endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 32, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(JULLAppleStyle.accent.opacity(0.35), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.45), radius: 36, y: 18)
        #if os(tvOS)
            // focusSection خاصة بـ tvOS/macOS؛ بلا حارس يفشل تجميع iOS.
            .focusSection()
            .onExitCommand { showPanel = false }
        #endif
        .onAppear {
            // التركيز يبدأ على أول اختيار فعلي، لا زر الإغلاق في الزاوية.
            if controller.isActive {
                panelFocus = .firstSync
            } else if !recents.isEmpty {
                panelFocus = .firstRecent
            } else if !quickChannels.isEmpty {
                panelFocus = .firstQuick
            } else {
                panelFocus = .firstChannel
            }
        }
    }

    /// أولوية مشغّلات الصورة الحالية من إعدادات عبدالرحمن نفسه.
    static var currentPicturePriority: [PlayerEngineKind] {
        PlayerEnginePriority.resolve(
            priorityRaw: UserDefaults.standard.string(forKey: PlayerSettings.enginePriorityKey) ?? "",
            legacyEngineRaw: UserDefaults.standard.string(forKey: PlayerSettings.engineKey)
                ?? PlayerEngineKind.defaultValue.rawValue
        )
    }

    static var currentPictureEngineRaw: String {
        currentPicturePriority.first?.rawValue ?? PlayerEngineKind.defaultValue.rawValue
    }

    /// اختيار مشغّل الصورة: يتصدّر أولويته المحفوظة (والبقية
    /// احتياط بترتيبها)، ويُوقف الذكي حتى لا يبدّله، وينعكس فوراً
    /// على القناة الحالية بإشعار للمشغّل المضيف.
    private func choosePictureEngine(_ kind: PlayerEngineKind) {
        let order = [kind] + Self.currentPicturePriority.filter { $0 != kind }
        UserDefaults.standard.set(PlayerEnginePriority.encode(order),
                                  forKey: PlayerSettings.enginePriorityKey)
        smartEngineOn = false
        UserDefaults.standard.set(false, forKey: JULLSmartEngine.enabledKey)
        pictureEngineRaw = kind.rawValue
        NotificationCenter.default.post(
            name: Notification.Name("jull.pictureEngineChoice"),
            object: nil, userInfo: ["engine": kind.rawValue]
        )
    }

    private var enginesSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeader("المشغّلات", "مشغّل الصورة ومشغّل صوت المعلّق", systemImage: "play.rectangle.on.rectangle")
            Text("مشغّل الصورة").font(.headline).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: engineGridCount), spacing: 12) {
                ForEach(PlayerEngineKind.available) { kind in
                    syncButton(kind.displayName, selected: !smartEngineOn && pictureEngineRaw == kind.rawValue) {
                        choosePictureEngine(kind)
                    }
                }
                syncButton("اختيار ذكي", selected: smartEngineOn) {
                    smartEngineOn = true
                    UserDefaults.standard.set(true, forKey: JULLSmartEngine.enabledKey)
                }
            }
            Text(smartEngineOn
                 ? "الذكي: HDR وDolby Atmos على AVPlayer، وبقية القنوات على VLCKit، والاحتياط بأولويتك."
                 : "اختيارك يتصدّر أولويتك وينعكس فوراً، وبقية المحركات احتياط بترتيبها إن فشل.")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            Text("مشغّل صوت المعلّق").font(.headline).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 2), spacing: 14) {
                syncButton("VLCKit", selected: controller.audioEngineRaw == "vlc") {
                    controller.setAudioEngine("vlc")
                }
                syncButton("AVPlayer", selected: controller.audioEngineRaw == "avplayer") {
                    controller.setAudioEngine("avplayer")
                }
            }
            Text("VLCKit أوسع توافقاً مع روابط Anis، وAVPlayer للروابط التي يفتحها فقط ويرجع لـVLCKit تلقائياً إن فشل. الصوت فقط دائماً بلا فيديو.")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeader("المعلّق الحالي", "المزامنة والصوت أثناء المشاهدة", systemImage: "waveform")
            HStack(spacing: 12) {
                Image(systemName: controller.isExternalSource ? "antenna.radiowaves.left.and.right" : "tv")
                    .font(.title3)
                    .frame(width: rowIconWidth, height: rowIconHeight)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(cleanDisplayName(controller.channelName ?? ""))
                        .font(.headline.weight(.semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%+.2f ث", controller.offsetSeconds))
                        .font(.headline).bold().monospacedDigit().lineLimit(1)
                    Text("فرق مقاس \(String(format: "%.2f", controller.measuredDelaySeconds)) ث")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            // الحالة والتشخيص بعرض الاستوديو كاملاً أسفل البطاقة،
            // لا محصورين بجانب عمود الفرق فيُقصّان بـ«…».
            if !controller.statusText.isEmpty {
                Label(controller.statusText,
                      systemImage: controller.reconnectAttempt > 0
                          ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(controller.reconnectAttempt > 0 ? .orange : .green)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !controller.diagnosticText.isEmpty {
                Text(controller.diagnosticText)
                    .font(.callout).foregroundStyle(.orange)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if controller.pauseRemaining > 0 {
                Label("المعلّق متوقف للمزامنة: يعود خلال \(String(format: "%.1f", controller.pauseRemaining)) ث",
                      systemImage: "timer")
                    .font(.headline).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(JULLAppleStyle.selectedFill, in: Capsule())
            }
            if picturePauseRemaining > 0 {
                VStack(alignment: .leading, spacing: 12) {
                    Label("الصورة متوقفة: تعود خلال \(String(format: "%.1f", picturePauseRemaining)) ث",
                          systemImage: "pause.circle.fill")
                        .font(.headline).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    syncButton("استئناف الصورة الآن") { cancelPicturePause(resume: true) }
                }
            }
            if let picturePauseMessage {
                Text(picturePauseMessage).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }

            Text("ضبط فرق التوقيت").font(.headline).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: offsetGridCount), spacing: 10) {
                ForEach(Array([-5.0, -1.0, -0.5, -0.25, -0.1].enumerated()), id: \.offset) { index, delta in
                    syncButton(String(format: "%+.2f ث", delta)) {
                        controller.shift(by: delta); saveCurrentToMemory()
                    }
                    // التركيز يبدأ هنا أعلى الاستوديو، لا زراً أسفل
                    // الشاشة خارج الرؤية فيعلق النزول بالريموت.
                    .focused($panelFocus, equals: index == 0 ? .firstSync : nil)
                }
                ForEach([0.1, 0.25, 0.5, 1.0, 5.0], id: \.self) { delta in
                    syncButton(String(format: "%+.2f ث", delta)) {
                        controller.shift(by: delta); saveCurrentToMemory()
                    }
                }
                syncButton("-0.05 ث") { controller.shift(by: -0.05); saveCurrentToMemory() }
                syncButton("+0.05 ث") { controller.shift(by: 0.05); saveCurrentToMemory() }
                syncButton("تصفير الفرق") { controller.resync(); saveCurrentToMemory() }
            }

            Text("مزامنة ذكية بحدث").font(.headline).lineLimit(1)
            Text("عند صافرة أو هتاف هدف: اضغط «سمعتها في المعلّق» لحظة سماعها، و«شاهدتها في الصورة» لحظة رؤيتها، بأي ترتيب، وأحسب الفرق وأطبّقه تلقائياً حتى خمس دقائق.")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                syncButton(eventMarkCommentator == nil ? "سمعتها في المعلّق الآن" : "✓ سُجلت في المعلّق",
                           selected: eventMarkCommentator != nil) { markEvent(commentator: true) }
                syncButton(eventMarkPicture == nil ? "شاهدتها في الصورة الآن" : "✓ سُجلت في الصورة",
                           selected: eventMarkPicture != nil) { markEvent(commentator: false) }
            }
            if eventMarkCommentator != nil || eventMarkPicture != nil {
                syncButton("إلغاء العلامتين") {
                    eventMarkCommentator = nil; eventMarkPicture = nil; smartSyncMessage = nil
                }
            }
            if let smartSyncMessage {
                Text(smartSyncMessage).font(.callout).foregroundStyle(.green)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach([30.0, 60.0, 120.0], id: \.self) { seconds in
                    syncButton("تأخير المعلّق \(Int(seconds)) ث") {
                        controller.shift(by: seconds); saveCurrentToMemory()
                    }
                }
            }

            Text("إيقاف الصورة للمزامنة").font(.headline).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach([1.0, 2.0, 3.0, 5.0, 10.0, 30.0, 60.0, 120.0], id: \.self) { seconds in
                    syncButton(String(format: "%.0f ث", seconds)) { pausePicture(seconds: seconds) }
                        .disabled(picturePauseRemaining > 0)
                }
            }

            volumeRow(title: "صوت المعلّق", systemImage: "mic.fill",
                      percent: controller.volumePercent,
                      minus: { stepCommentatorVolume(-10) },
                      plus: { stepCommentatorVolume(10) })
            volumeRow(title: "صوت الجمهور", systemImage: "person.3.fill",
                      percent: Int(stadiumLevel * 100),
                      minus: { stepStadiumVolume(-0.1) },
                      plus: { stepStadiumVolume(0.1) })

            Button {
                togglePictureMute()
            } label: {
                Label(pictureMuted ? "إلغاء كتم صوت معلّق الفيديو" : "كتم صوت معلّق الفيديو",
                      systemImage: pictureMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.headline).lineLimit(1)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(CommentatorFocusButtonStyle(selected: pictureMuted))

            if !controller.isExternalSource {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                    #if canImport(UIKit)
                        syncButton(controller.showVideo ? "إخفاء PiP" : "إظهار PiP") {
                            controller.setShowVideo(!controller.showVideo)
                        }
                        syncButton("حجم PiP") { controller.cyclePipSize() }
                        syncButton("ركن PiP") { controller.cyclePipCorner() }
                    #endif
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: bottomGridCount), spacing: 12) {
                syncButton("متوازن") {
                    controller.setVolume(percent: 100)
                    applyStadiumLevel(0.15)
                    saveCurrentToMemory()
                }
                Button("تطبيق المزامنة وإغلاق") {
                    saveCurrentToMemory(); showPanel = false
                }
                .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .buttonStyle(CommentatorFocusButtonStyle(selected: true))
                syncButton("إيقاف المعلّق") {
                    saveCurrentToMemory(); controller.stop(); restoreStadiumVolume()
                }
            }
        }
    }

    /// قنوات عربية سريعة من اشتراك عبدالرحمن نفسه، صفوف واسعة
    /// بأسماء كاملة نظيفة، ويبقى الاستوديو مفتوحاً للمزامنة فوراً.
    private var quickSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("قنوات عربية سريعة", "اختيار بضغطة واحدة من اشتراكك", systemImage: "bolt.fill")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(quickChannels.enumerated()), id: \.element.id) { index, stream in
                    Button { pick(stream) } label: { channelRow(stream) }
                        .buttonStyle(CommentatorFocusButtonStyle(
                            selected: controller.channelName == stream.name))
                        .focused($panelFocus, equals: index == 0 ? .firstQuick : nil)
                }
            }
        }
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("اقتران مقترح — أخيراً", "ضغطة واحدة: معلّقك العربي الأخير مع فرقه وصوته المحفوظين", systemImage: "clock.arrow.circlepath")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(recents.enumerated()), id: \.element.id) { index, entry in
                    Button { pickRecent(entry) } label: {
                        HStack(spacing: 20) {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .frame(width: rowIconWidth, height: rowIconHeight)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(cleanDisplayName(entry.name))
                                    .font(.headline.weight(.semibold)).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                Text("فرق \(String(format: "%+.1f", entry.offsetSeconds)) ث • جمهور \(Int(entry.stadiumLevel * 100))٪")
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if controller.channelName == entry.name {
                                Image(systemName: "waveform").foregroundStyle(.green)
                            }
                        }
                        .padding(.horizontal, rowPadding).padding(.vertical, 14)
                    }
                    .buttonStyle(CommentatorFocusButtonStyle(
                        selected: controller.channelName == entry.name))
                    .focused($panelFocus, equals: index == 0 ? .firstRecent : nil)
                }
            }
        }
    }

    private var stadiumSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("أجواء الملعب", "مستوى صوت الجمهور مع المعلّق", systemImage: "person.3.fill")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: presetGridCount), spacing: 12) {
                ForEach([(label: "صامت", level: Float(0)), (label: "أجواء خفيفة", level: Float(0.15)), (label: "متوازن", level: Float(0.5)), (label: "كامل", level: Float(1.0))], id: \.label) { preset in
                    Button {
                        if levelBeforeCommentator == nil {
                            levelBeforeCommentator = playerVolume?.level
                        }
                        applyStadiumLevel(preset.level)
                        if controller.isActive {
                            saveCurrentToMemory()
                        }
                    } label: {
                        Text(preset.label)
                            .font(.headline)
                            .fontWeight(stadiumLevel == preset.level ? .bold : .regular)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                    .buttonStyle(CommentatorFocusButtonStyle(selected: stadiumLevel == preset.level))
                }
            }
            Toggle("استئناف آخر معلّق تلقائياً عند فتح قناة مباشرة", isOn: $autoResume)
                .font(.headline)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: autoResume) { _, value in
                    CommentatorMemory.autoResume = value
                }
        }
    }


    /// صف قناة بهوية JULL: شعار، اسم كامل بسطرين عند الحاجة، وحالة
    /// (مفضلة/يعمل الآن)، بمساحة واسعة وتركيز أبيض هادئ.
    private func channelRow(_ stream: LiveStream) -> some View {
        HStack(spacing: 20) {
            CachedAsyncImage(url: URL(string: stream.streamIcon ?? ""), maxPixelSize: 120) { phase in
                switch phase {
                case let .success(image):
                    image.resizable().aspectRatio(contentMode: .fit)
                default:
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: rowIconWidth, height: rowIconHeight)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(cleanDisplayName(stream.name)).font(.headline.weight(.semibold)).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                if controller.channelName == stream.name {
                    Text(controller.statusText.isEmpty ? "المعلّق الحالي" : controller.statusText)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if stream.isFavorite {
                Image(systemName: "heart.fill").foregroundStyle(.red)
            }
            if controller.channelName == stream.name {
                Image(systemName: "waveform").foregroundStyle(.green)
            }
        }
        .padding(.horizontal, rowPadding)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("بحث في قنواتي", "كل قنوات اشتراكك بالاسم", systemImage: "magnifyingglass")
                // حقل البحث خلف زر حتى لا يلتقط التركيز في طريق التنقل.
                Button(showSearchField ? "إخفاء البحث" : "بحث بالاسم") {
                    showSearchField.toggle()
                    if !showSearchField { searchText = "" }
                }
                .font(.headline)
                .lineLimit(1)
                
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .buttonStyle(CommentatorFocusButtonStyle())
            }
            if showSearchField {
                TextField("ابحث عن قناة المعلّق...", text: $searchText)
                    .font(.title3)
                    .onChange(of: searchText) { _, _ in scheduleSearch() }
            }

            if results.isEmpty {
                Text(searchText.isEmpty
                    ? "لا توجد قنوات مفضلة — اضغط «بحث بالاسم»."
                    : "لا نتائج مطابقة.")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                Text("عرض \(results.count) من \(searchTotal) نتيجة")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, stream in
                        Button {
                            pick(stream)
                        } label: {
                            channelRow(stream)
                        }
                        .buttonStyle(CommentatorFocusButtonStyle())
                        .focused($panelFocus, equals: index == 0 ? .firstChannel : nil)
                        .onAppear {
                            if index == results.count - 1, results.count < searchTotal {
                                searchLimit += 30
                                loadResults()
                            }
                        }
                    }
                }
                if results.count < searchTotal {
                    Button("عرض المزيد من النتائج (\(searchTotal - results.count) متبقية)") {
                        searchLimit += 30
                        loadResults()
                    }
                    .font(.headline).padding(.horizontal, 18).padding(.vertical, 12)
                    .buttonStyle(CommentatorFocusButtonStyle())
                }
            }
        }
    }

    /// تصفح مجلدات/تصنيفات قنواته بحرية بالريموت: كل مجلدات البث
    /// المباشر الظاهرة، وقنوات المجلد كاملة بتحميل تدريجي وعدّاد.
    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("مجلداتي", "تصفح مجلدات قنواتك على راحتك", systemImage: "folder.fill")
                Button(showBrowse ? "إخفاء المجلدات" : "فتح المجلدات") {
                    showBrowse.toggle()
                    if showBrowse { loadCategories() }
                }
                .font(.headline).lineLimit(1)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .buttonStyle(CommentatorFocusButtonStyle())
            }
            if showBrowse {
                if let category = selectedCategory {
                    VStack(alignment: .leading, spacing: 10) {
                        Button("رجوع للمجلدات") { selectedCategory = nil }
                            .font(.headline).lineLimit(1)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .buttonStyle(CommentatorFocusButtonStyle())
                        Text("\(cleanDisplayName(category.name)): عرض \(categoryChannels.count) من \(categoryTotal) قناة")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(categoryChannels.enumerated()), id: \.element.id) { index, stream in
                            Button { pick(stream) } label: {
                                channelRow(stream)
                            }
                            .buttonStyle(CommentatorFocusButtonStyle())
                            .onAppear {
                                if index == categoryChannels.count - 1,
                                   categoryChannels.count < categoryTotal {
                                    categoryLimit += 30
                                    loadCategoryChannels()
                                }
                            }
                        }
                    }
                    if categoryChannels.count < categoryTotal {
                        Button("عرض المزيد (\(categoryTotal - categoryChannels.count) متبقية)") {
                            categoryLimit += 30
                            loadCategoryChannels()
                        }
                        .font(.headline).padding(.horizontal, 18).padding(.vertical, 12)
                        .buttonStyle(CommentatorFocusButtonStyle())
                    }
                } else {
                    Text("عرض \(min(categoryWindow, browseCategories.count)) من \(browseCategories.count) مجلداً")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(browseCategories.prefix(categoryWindow))) { category in
                            Button {
                                selectedCategory = category
                                categoryLimit = 30
                                loadCategoryChannels()
                            } label: {
                                HStack(spacing: 16) {
                                    Image(systemName: "folder")
                                    Text(cleanDisplayName(category.name)).font(.title3).lineLimit(2)
                                    Spacer()
                                }
                                .padding(.horizontal, 18).padding(.vertical, 14)
                            }
                            .buttonStyle(CommentatorFocusButtonStyle())
                        }
                    }
                    if browseCategories.count > categoryWindow {
                        Button("عرض المزيد من المجلدات (\(browseCategories.count - categoryWindow) متبقية)") {
                            categoryWindow += 40
                        }
                        .font(.headline).padding(.horizontal, 18).padding(.vertical, 12)
                        .buttonStyle(CommentatorFocusButtonStyle())
                    }
                }
            }
        }
    }

    private func loadCategories() {
        let descriptor = FetchDescriptor<Category>(
            predicate: #Predicate<Category> { $0.typeRaw == "live" && !$0.isHidden },
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.name)]
        )
        browseCategories = (try? modelContext.fetch(descriptor)) ?? []
    }

    private func loadCategoryChannels() {
        guard let category = selectedCategory else { return }
        let cid = category.id
        var descriptor = FetchDescriptor<LiveStream>(
            predicate: #Predicate<LiveStream> { $0.categoryId == cid && !$0.isHidden }
        )
        categoryTotal = (try? modelContext.fetchCount(descriptor)) ?? 0
        descriptor.fetchLimit = categoryLimit
        let fetched = (try? modelContext.fetch(descriptor)) ?? []
        categoryChannels = fetched.sorted { $0.name < $1.name }
    }


    /// حذف كل المصادر الخارجية دفعة واحدة: إيقاف المعلّق
    /// الخارجي العامل وتنظيف ذاكرته حتى لا يستأنف مصدراً محذوفاً.
    private func deleteAllExternalSources() {
        let deletedURLs = Set(externalSources.map(\.urlString))
        if controller.isActive, controller.isExternalSource {
            controller.stop()
            restoreStadiumVolume()
        }
        externalSources = []
        ExternalAudioStore.sources = []
        editingSourceID = nil
        CommentatorMemory.recents = CommentatorMemory.recents.filter {
            $0.isExternal != true && !deletedURLs.contains($0.urlString)
        }
        recents = CommentatorMemory.recents
        importMessage = "حُذفت كل المصادر الخارجية."
    }

    private var externalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("مصادر صوتية خارجية", "مصادر تضيفها بنفسك مثل Anis", systemImage: "antenna.radiowaves.left.and.right")
            Text("الصق رابط صوتية من خدمتك، أو نص ملف cfg/M3U، وسيظهر هنا للاختيار كمعلّق.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            // حقول الإضافة والإدارة خلف زر حتى لا تعترض تنقل الريموت.
            Button(showSourceForm ? "إخفاء الإضافة والإدارة" : "إضافة أو إدارة مصدر خارجي") {
                showSourceForm.toggle()
            }
            .font(.headline)
            .lineLimit(1)
            
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .buttonStyle(CommentatorFocusButtonStyle())

            if !externalSources.isEmpty {
                Button(role: .destructive) {
                    confirmDeleteAllExternal = true
                } label: {
                    Label("حذف كل المصادر الخارجية (\(externalSources.count))", systemImage: "trash")
                }
                .font(.headline)
                .lineLimit(1)
                
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .buttonStyle(CommentatorFocusButtonStyle())
                .confirmationDialog(
                    "حذف كل المصادر الخارجية؟",
                    isPresented: $confirmDeleteAllExternal,
                    titleVisibility: .visible
                ) {
                    Button("حذف الكل", role: .destructive) { deleteAllExternalSources() }
                    Button("إلغاء", role: .cancel) {}
                } message: {
                    Text("ستُحذف كل المصادر الخارجية المحفوظة دفعة واحدة، ويتوقف أي معلّق خارجي يعمل الآن. لا يمكن التراجع.")
                }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(externalSources.prefix(externalWindow))) { source in
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                pickExternal(source)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.circle.fill")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cleanDisplayName(source.name))
                                            .font(.headline.weight(.semibold))
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, rowPadding)
                                .padding(.vertical, 14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(CommentatorFocusButtonStyle())

                            if showSourceForm {
                            HStack(spacing: 10) {
                            Button {
                                editingSourceID = source.id
                                newSourceName = source.name
                                newSourceText = source.urlString
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .buttonStyle(CommentatorFocusButtonStyle())
                            Button(role: .destructive) {
                                externalSources.removeAll { $0.id == source.id }
                                ExternalAudioStore.sources = externalSources
                            } label: {
                                Image(systemName: "trash")
                            }
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .buttonStyle(CommentatorFocusButtonStyle())
                            }
                            }
                        }
                    }
                    if externalSources.count > externalWindow {
                        Button("عرض المزيد من المصادر (\(externalSources.count - externalWindow) متبقية)") {
                            externalWindow += 15
                        }
                        .font(.headline).padding(.horizontal, 18).padding(.vertical, 12)
                        .buttonStyle(CommentatorFocusButtonStyle())
                    }
                }
            }

            if showSourceForm {
            TextField("اسم المصدر (اختياري)", text: $newSourceName)
                .font(.title3)
            TextField("الصق الرابط أو نص cfg/M3U هنا", text: $newSourceText, axis: .vertical)
                .font(.title3)
                .lineLimit(1...4)

            VStack(alignment: .leading, spacing: 12) {
                #if os(iOS)
                    Button("لصق من الحافظة") {
                        if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                            newSourceText = pasted
                            addExternalSources()
                        } else {
                            importMessage = "الحافظة فارغة: انسخ رابط FoX أو نص cfg أولاً."
                        }
                    }
                    .font(.headline)
                    .lineLimit(1)
                    
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .buttonStyle(CommentatorFocusButtonStyle())
                #endif
                Button(editingSourceID == nil ? "إضافة المصدر" : "حفظ التعديل") {
                    addExternalSources()
                }
                .font(.headline)
                .lineLimit(1)
                
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .buttonStyle(CommentatorFocusButtonStyle())
                if editingSourceID != nil {
                    Button("إلغاء التعديل") {
                        editingSourceID = nil
                        newSourceName = ""
                        newSourceText = ""
                    }
                    .font(.headline)
                    .lineLimit(1)
                    
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .buttonStyle(CommentatorFocusButtonStyle())
                }
                if let importMessage {
                    Text(importMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            }
        }
    }

    private func addExternalSources() {
        let parsed = ExternalAudioStore.parse(
            newSourceText,
            fallbackName: newSourceName.trimmingCharacters(in: .whitespaces)
        )
        guard !parsed.isEmpty else {
            importMessage = "لم أجد رابطاً صالحاً يبدأ بـ http في النص الملصق."
            return
        }
        if let editingSourceID, let first = parsed.first,
           let index = externalSources.firstIndex(where: { $0.id == editingSourceID }) {
            externalSources[index].name = first.name
            externalSources[index].urlString = first.urlString
            importMessage = "تم حفظ التعديل."
        } else {
            var added = 0
            for source in parsed
            where !externalSources.contains(where: { $0.urlString == source.urlString }) {
                externalSources.append(source)
                added += 1
            }
            importMessage = added > 0
                ? "أُضيف \(added) مصدر صوتي."
                : "هذا المصدر موجود أصلاً."
        }
        ExternalAudioStore.sources = externalSources
        // بلا اختبار بعد الاستيراد: أي فحص يحجز جلسة توكن المصدر
        // الواحدة فيُرفض التشغيل نفسه. الاختيار المباشر هو الاختبار.
        editingSourceID = nil
        newSourceName = ""
        newSourceText = ""
    }

    private func resolvedURL(for source: ExternalAudioSource) async -> URL? {
        // بلا فحص: توكن Anis جلسة واحدة، والفحص قبل التشغيل
        // يحجزها فيُرفض التشغيل نفسه بـ403. https مباشرة.
        guard let url = source.url else { return nil }
        return ExternalAudioStore.httpsVariant(of: url) ?? url
    }

    private func pickExternal(_ source: ExternalAudioSource) {
        guard source.url != nil else { return }
        if levelBeforeCommentator == nil {
            levelBeforeCommentator = playerVolume?.level
        }
        Task {
            guard let url = await resolvedURL(for: source) else { return }
            let saved = CommentatorMemory.entry(for: url)
            if let saved {
                stadiumLevel = saved.stadiumLevel
                controller.setVolume(percent: saved.commentatorVolume ?? 100)
            }
            controller.start(name: source.name, url: url, initialOffset: CommentatorMemory.pairOffset(picture: pictureKey, url: url) ?? saved?.offsetSeconds ?? 0, external: true)
            if pictureMuted { stadiumBeforeMute = stadiumLevel > 0 ? stadiumLevel : stadiumBeforeMute; stadiumLevel = 0 }
            playerVolume?.setLevel(stadiumLevel)
            saveCurrentToMemory()
            // يبقى الاستوديو مفتوحاً للمزامنة فوراً بعد الاختيار.
        }
    }

    // MARK: - المنطق

    /// بحث محدود بكلمات القنوات العربية الرياضية في اشتراكه،
    /// مرة واحدة عند أول فتح، وترتيب beIN 1-4 أولاً.
    private func loadQuickChannels() {
        guard !quickLoaded else { return }
        quickLoaded = true
        let keywords = ["beIN", "SSC", "الكأس", "ثمانية"]
        var found: [LiveStream] = []
        var seen = Set<String>()
        for keyword in keywords {
            // بلا فرز قاعدة: الفرز على ٥٧ ألف قناة لكل كلمة كان
            // مسحاً كاملاً؛ الحد يوقف الجلب مبكراً والترتيب في الذاكرة.
            var descriptor = FetchDescriptor<LiveStream>(
                predicate: #Predicate<LiveStream> { $0.name.contains(keyword) && !$0.isHidden }
            )
            descriptor.fetchLimit = 10
            for stream in (try? modelContext.fetch(descriptor)) ?? [] {
                let key = "\(stream.id)"
                if seen.insert(key).inserted {
                    found.append(stream)
                }
            }
        }
        quickChannels = Array(found.sorted { quickRank($0.name) < quickRank($1.name) }.prefix(6))
    }

    private func quickRank(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("bein") {
            let number = name.compactMap { $0.wholeNumberValue }.first ?? 9
            return number
        }
        if lower.contains("ssc") { return 20 }
        if name.contains("الكأس") { return 30 }
        if name.contains("ثمانية") || lower.contains("thmanyah") { return 40 }
        if name.contains("أبوظبي") { return 50 }
        return 60
    }

    /// علامة حدث للمزامنة الذكية: الفرق بين لحظتي الحدث في
    /// المعلّق والصورة هو فرق التوقيت نفسه، يُطبَّق فور اكتمال
    /// العلامتين: المعلّق المتقدم يُؤخَّر بإيقافه، والصورة
    /// المتقدمة تُوقَف حتى يلحقها المعلّق، ويُحفظ الفرق للزوج.
    private func markEvent(commentator: Bool) {
        if commentator { eventMarkCommentator = Date() } else { eventMarkPicture = Date() }
        guard let heard = eventMarkCommentator, let seen = eventMarkPicture else {
            smartSyncMessage = commentator
                ? "سجلت لحظة الحدث في المعلّق، اضغط «شاهدتها في الصورة» عند رؤيتها."
                : "سجلت لحظة الحدث في الصورة، اضغط «سمعتها في المعلّق» عند سماعها."
            return
        }
        eventMarkCommentator = nil; eventMarkPicture = nil
        let delta = seen.timeIntervalSince(heard)
        guard abs(delta) <= 300 else {
            smartSyncMessage = "الفرق أكبر من خمس دقائق، أعد العلامتين على حدث واحد."
            return
        }
        if delta > 0.3 {
            controller.shift(by: delta)
            saveCurrentToMemory()
            smartSyncMessage = "المعلّق كان متقدماً \(String(format: "%.1f", delta)) ث، أخّرته تلقائياً حتى يطابق الصورة."
        } else if delta < -0.3 {
            guard NowPlayingService.shared.jullMainIsPlaying else {
                smartSyncMessage = "الصورة متقدمة \(String(format: "%.1f", -delta)) ث لكنها متوقفة أصلاً، شغّلها ثم أعد العلامتين."
                return
            }
            smartSyncMessage = "الصورة كانت متقدمة \(String(format: "%.1f", -delta)) ث، أوقفتها تلقائياً حتى يلحقها المعلّق."
            pausePicture(seconds: -delta)
        } else {
            smartSyncMessage = "الصورة والمعلّق متطابقان تقريباً، لا ضبط لازم."
        }
    }

    /// إيقاف الصورة الرئيسية مدة معلومة عبر نقل التشغيل المشترك
    /// لكل المحركات الخمسة، مع عدّاد صادق واستئناف تلقائي.
    /// الفرق المسجل ينقص بنفس المدة لأن الصورة تأخرت.
    private func pausePicture(seconds: Double) {
        guard picturePauseRemaining <= 0 else { return }
        guard NowPlayingService.shared.jullMainIsPlaying else {
            picturePauseMessage = "الصورة متوقفة أصلاً، فلم أوقفها مرة ثانية."
            return
        }
        picturePauseMessage = nil
        NowPlayingService.shared.jullPauseMain()
        controller.adjustOffset(by: -seconds)
        saveCurrentToMemory()
        let deadline = Date().addingTimeInterval(seconds)
        picturePauseRemaining = seconds
        picturePauseTask?.cancel()
        picturePauseTask = Task {
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                picturePauseRemaining = max(0, remaining)
                if remaining <= 0 {
                    NowPlayingService.shared.jullPlayMain()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func cancelPicturePause(resume: Bool) {
        guard picturePauseRemaining > 0 else { return }
        let remaining = picturePauseRemaining
        picturePauseTask?.cancel()
        picturePauseRemaining = 0
        if resume {
            // استئناف مبكر: الفرق يعود بمقدار ما لم يُستهلك.
            controller.adjustOffset(by: remaining)
            saveCurrentToMemory()
            NowPlayingService.shared.jullPlayMain()
        }
    }

    @State private var searchTask: Task<Void, Never>?

    /// بحث معلّق بلا تقطيع: تهدئة ٢٥٠ms، مطابقة على الاسم
    /// المطبّع عربياً، بلا فرز قاعدة بيانات يهزم الحد، والفرز
    /// الخفيف في الذاكرة على ٦٠ نتيجة فقط.
    private func scheduleSearch() {
        searchLimit = 30
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            loadResults()
        }
    }

    private func loadResults() {
        let query = ArabicSearchNormalizer.normalize(
            searchText.trimmingCharacters(in: .whitespaces))
        var descriptor: FetchDescriptor<LiveStream>
        if query.isEmpty {
            descriptor = FetchDescriptor(
                predicate: #Predicate<LiveStream> { $0.isFavorite && !$0.isHidden }
            )
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate<LiveStream> {
                    $0.normalizedName.contains(query) && !$0.isHidden
                }
            )
        }
        searchTotal = (try? modelContext.fetchCount(descriptor)) ?? 0
        descriptor.fetchLimit = searchLimit
        let fetched = (try? modelContext.fetch(descriptor)) ?? []
        results = fetched.sorted {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            return $0.name < $1.name
        }
    }

    private func pick(_ stream: LiveStream) {
        let playlists = (try? modelContext.fetch(FetchDescriptor<Playlist>())) ?? []
        guard let media = PlayableMedia.from(stream: stream, ownedByOneOf: playlists) else { return }
        if levelBeforeCommentator == nil {
            levelBeforeCommentator = playerVolume?.level
        }
        // إن سبق استخدام هذه القناة كمعلّق، استعد فرق توقيتها
        // ومستوى صوت الملعب المحفوظين لها.
        let saved = CommentatorMemory.entry(for: media.url)
        if let saved {
            stadiumLevel = saved.stadiumLevel
            controller.setVolume(percent: saved.commentatorVolume ?? 100)
        }
        controller.start(name: stream.name, url: media.url, initialOffset: CommentatorMemory.pairOffset(picture: pictureKey, url: media.url) ?? saved?.offsetSeconds ?? 0)
        if pictureMuted { stadiumBeforeMute = stadiumLevel > 0 ? stadiumLevel : stadiumBeforeMute; stadiumLevel = 0 }
        playerVolume?.setLevel(stadiumLevel)
        saveCurrentToMemory()
        // يبقى الاستوديو مفتوحاً للمزامنة فوراً بعد الاختيار.
    }

    private func pickRecent(_ entry: CommentatorMemoryEntry) {
        guard let url = entry.url else { return }
        if levelBeforeCommentator == nil {
            levelBeforeCommentator = playerVolume?.level
        }
        stadiumLevel = entry.stadiumLevel
        controller.setVolume(percent: entry.commentatorVolume ?? 100)
        // ذاكرة قديمة بلا علم خارجي: مطابقة الرابط مع المصادر
        // الخارجية المحفوظة تحسمه، واسم المصدر يصلح اسماً مشوهاً.
        let matchedSource = externalSources.first { $0.urlString == entry.urlString }
        let external = entry.isExternal ?? (matchedSource != nil)
        controller.start(name: matchedSource?.name ?? entry.name, url: url, initialOffset: CommentatorMemory.pairOffset(picture: pictureKey, url: url) ?? entry.offsetSeconds, external: external)
        if pictureMuted { stadiumBeforeMute = stadiumLevel > 0 ? stadiumLevel : stadiumBeforeMute; stadiumLevel = 0 }
        playerVolume?.setLevel(stadiumLevel)
        saveCurrentToMemory()
        // يبقى الاستوديو مفتوحاً للمزامنة فوراً بعد الاختيار.
    }

    private func saveCurrentToMemory() {
        guard let name = controller.channelName, let url = controller.activeURL else { return }
        CommentatorMemory.remember(
            name: name, url: url,
            offset: controller.offsetSeconds,
            stadium: pictureMuted ? stadiumBeforeMute : stadiumLevel,
            commentatorVolume: controller.volumePercent,
            isExternal: controller.isExternalSource
        )
        CommentatorMemory.rememberPair(picture: pictureKey, url: url, offset: controller.offsetSeconds)
        recents = CommentatorMemory.recents
    }

    private func stepCommentatorVolume(_ delta: Int) {
        controller.setVolume(percent: min(100, max(0, controller.volumePercent + delta)))
        saveCurrentToMemory()
    }

    private func togglePictureMute() {
        pictureMuted.toggle()
        UserDefaults.standard.set(pictureMuted, forKey: "jull.commentator.pictureMuted.v1")
        if pictureMuted {
            stadiumBeforeMute = stadiumLevel > 0 ? stadiumLevel : 0.15
            stadiumLevel = 0
        } else {
            stadiumLevel = stadiumBeforeMute > 0 ? stadiumBeforeMute : 0.15
        }
        playerVolume?.setLevel(stadiumLevel)
        saveCurrentToMemory()
    }

    private func stepStadiumVolume(_ delta: Float) {
        applyStadiumLevel(min(1, max(0, (stadiumLevel + delta) * 10).rounded() / 10))
        saveCurrentToMemory()
    }

    /// ضبط صوت الجمهور صراحة يلغي كتم صوت الفيديو حتى لا يخالف
    /// الزرُّ المسموعَ، وينعكس فوراً على محرك الصورة.
    private func applyStadiumLevel(_ level: Float) {
        if pictureMuted, level > 0 {
            pictureMuted = false
            UserDefaults.standard.set(false, forKey: "jull.commentator.pictureMuted.v1")
        }
        stadiumLevel = level
        playerVolume?.setLevel(level)
    }

    private func restoreStadiumVolume() {
        if let levelBeforeCommentator {
            playerVolume?.setLevel(levelBeforeCommentator)
            self.levelBeforeCommentator = nil
        }
    }
}

// إعادة تشغيل بناء بعد إلغاء GitHub لعدم توفر Runner.
