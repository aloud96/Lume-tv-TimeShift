//
//  CommentatorOverlay.swift
//  JULL (based on Lume, AGPL-3.0)
//
//  ميزة المعلّق: أثناء تشغيل قناة مباشرة (صورة)، تشغيل قناة ثانية
//  كمصدر صوت فقط (معلّق عربي) بمشغّل VLC مستقل، مع خفض صوت
//  القناة الأصلية (صوت الملعب) وضبط فرق التوقيت يدوياً.
//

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
final class CommentatorController {
    private(set) var channelName: String?
    private(set) var offsetSeconds: Double = 0
    private(set) var isPlaying = false
    /// إظهار صورة قناة المعلّق في نافذة مصغّرة (PiP داخل المشغّل)
    /// لضبط المزامنة بالعين. الافتراضي صوت فقط توفيراً للمعالج.
    private(set) var showVideo = false

    @ObservationIgnored private let player = VLCMediaPlayer()
    #if canImport(UIKit)
        @ObservationIgnored let videoDrawable = CommentatorVideoDrawable()
    #endif
    @ObservationIgnored private var currentURL: URL?
    @ObservationIgnored private var delayTask: Task<Void, Never>?

    var isActive: Bool {
        channelName != nil
    }

    func start(name: String, url: URL) {
        delayTask?.cancel()
        channelName = name
        currentURL = url
        offsetSeconds = 0
        play(url: url)
    }

    func stop() {
        delayTask?.cancel()
        player.stop()
        player.drawable = nil
        channelName = nil
        currentURL = nil
        offsetSeconds = 0
        isPlaying = false
        showVideo = false
    }

    /// تبديل صورة المعلّق. خيار `:no-video` يُضبط على الوسائط،
    /// فالتبديل يعيد تشغيل القناة من حافة البث المباشر ويصفّر
    /// فرق التوقيت — اضبط المزامنة بعد إظهار الصورة.
    func setShowVideo(_ show: Bool) {
        guard show != showVideo else { return }
        showVideo = show
        if isActive, let currentURL {
            offsetSeconds = 0
            play(url: currentURL)
        }
    }

    /// ضبط فرق التوقيت: قيمة موجبة تؤخّر صوت المعلّق (إيقاف مؤقت
    /// بنفس المدة)، وقيمة سالبة تعيد تشغيله من حافة البث المباشر
    /// فيتقدّم على الصورة. تقريبي بطبيعة البث المباشر، ويُضبط
    /// بالتجربة مثل تطبيق JULL الأصلي.
    func shift(by delta: Double) {
        guard isActive else { return }
        offsetSeconds += delta
        if delta > 0 {
            player.pause()
            isPlaying = false
            delayTask?.cancel()
            delayTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delta))
                guard let self, !Task.isCancelled, self.isActive else { return }
                self.player.play()
                self.isPlaying = true
            }
        } else if let currentURL {
            play(url: currentURL)
        }
    }

    func resync() {
        offsetSeconds = 0
        if let currentURL {
            play(url: currentURL)
        }
    }

    private func play(url: URL) {
        player.stop()
        let media = VLCMedia(url: url)
        #if canImport(UIKit)
            if showVideo {
                player.drawable = videoDrawable
            } else {
                player.drawable = nil
                media.addOption(":no-video")
            }
        #else
            media.addOption(":no-video")
        #endif
        media.addOption(":network-caching=3000")
        media.addOption(":live-caching=3000")
        media.addOption(":http-reconnect=1")
        player.media = media
        player.audio?.volume = 100
        player.play()
        isPlaying = true
    }
}

/// زر المعلّق ولوحة اختياره وضبطه، تظهر فوق المشغّل في البث
/// المباشر على tvOS.
struct CommentatorOverlay: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerVolumeStore.self) private var playerVolume: PlayerVolumeStore?
    @Query private var playlists: [Playlist]

    @State private var controller = CommentatorController()
    @State private var showPanel = false
    @State private var searchText = ""
    @State private var results: [LiveStream] = []
    @State private var stadiumLevel: Float = 0.15
    @State private var levelBeforeCommentator: Float?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .allowsHitTesting(false)

            if showPanel {
                panel
                    .frame(maxWidth: 760)
                    .padding(40)
            } else {
                Button {
                    showPanel = true
                    loadResults()
                } label: {
                    Label(
                        controller.isActive
                            ? "المعلّق: \(controller.channelName ?? "")"
                            : "إضافة معلّق",
                        systemImage: "waveform"
                    )
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(36)
            }
        }
        #if canImport(UIKit)
            .overlay(alignment: .bottomLeading) {
                if controller.isActive, controller.showVideo {
                    VStack(alignment: .leading, spacing: 8) {
                        CommentatorVideoSurface(drawable: controller.videoDrawable)
                            .frame(width: 480, height: 270)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(.white.opacity(0.35), lineWidth: 2)
                            )
                        Label(
                            "صورة المعلّق: \(controller.channelName ?? "")",
                            systemImage: "pip"
                        )
                        .font(.callout).bold()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(36)
                    .allowsHitTesting(false)
                }
            }
        #endif
        .onDisappear {
            controller.stop()
            restoreStadiumVolume()
        }
    }

    // MARK: - اللوحة

    private var panel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("المعلّق (الصوت)", systemImage: "waveform")
                    .font(.title3).bold()
                Spacer()
                Button("إغلاق") { showPanel = false }
            }

            if controller.isActive {
                Text("القناة الصوتية: \(controller.channelName ?? "")  •  فرق التوقيت: \(String(format: "%+.1f", controller.offsetSeconds)) ث")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    ForEach([-5.0, -1.0, -0.2, 0.2, 1.0, 5.0], id: \.self) { delta in
                        Button(String(format: "%+.1f ث", delta)) {
                            controller.shift(by: delta)
                        }
                    }
                    Button("تصفير") { controller.resync() }
                }

                HStack(spacing: 12) {
                    #if canImport(UIKit)
                        Button(controller.showVideo ? "إخفاء صورة المعلّق" : "إظهار صورة المعلّق (PiP)") {
                            controller.setShowVideo(!controller.showVideo)
                        }
                    #endif
                    Button("صوت الملعب: \(Int(stadiumLevel * 100))٪") {
                        cycleStadiumVolume()
                    }
                    Button("إيقاف المعلّق", role: .destructive) {
                        controller.stop()
                        restoreStadiumVolume()
                    }
                }
            }

            TextField("ابحث عن قناة المعلّق...", text: $searchText)
                .onChange(of: searchText) { _, _ in loadResults() }

            if results.isEmpty {
                Text(searchText.isEmpty
                    ? "لا توجد قنوات مفضلة — ابحث باسم قناة المعلّق."
                    : "لا نتائج مطابقة.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(results, id: \.id) { stream in
                            Button {
                                pick(stream)
                            } label: {
                                HStack(spacing: 14) {
                                    if stream.isFavorite {
                                        Image(systemName: "heart.fill")
                                            .foregroundStyle(.red)
                                    }
                                    Text(stream.name)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
        }
        .padding(28)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 28))
    }

    // MARK: - المنطق

    private func loadResults() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var descriptor: FetchDescriptor<LiveStream>
        if query.isEmpty {
            descriptor = FetchDescriptor(
                predicate: #Predicate<LiveStream> { $0.isFavorite && !$0.isHidden },
                sortBy: [SortDescriptor(\.name)]
            )
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate<LiveStream> { $0.name.contains(query) && !$0.isHidden },
                sortBy: [SortDescriptor(\.name)]
            )
        }
        descriptor.fetchLimit = 60
        results = (try? modelContext.fetch(descriptor)) ?? []
    }

    private func pick(_ stream: LiveStream) {
        guard let media = PlayableMedia.from(stream: stream, ownedByOneOf: playlists) else { return }
        if levelBeforeCommentator == nil {
            levelBeforeCommentator = playerVolume?.level
        }
        controller.start(name: stream.name, url: media.url)
        playerVolume?.setLevel(stadiumLevel)
        showPanel = false
    }

    private func cycleStadiumVolume() {
        let levels: [Float] = [0, 0.15, 0.5, 1.0]
        let index = levels.firstIndex(of: stadiumLevel) ?? 1
        stadiumLevel = levels[(index + 1) % levels.count]
        playerVolume?.setLevel(stadiumLevel)
    }

    private func restoreStadiumVolume() {
        if let levelBeforeCommentator {
            playerVolume?.setLevel(levelBeforeCommentator)
            self.levelBeforeCommentator = nil
        }
    }
}
