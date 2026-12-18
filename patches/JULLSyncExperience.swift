//
//  JULLSyncExperience.swift
//  JULL
//
//  ثيم المزامنة الجديد: هوية JULL بروح Apple، عربي RTL كامل، دائرة
//  نظيفة بلا أيقونات متداخلة على النص. المزامنة تعمل في الخلفية دائماً؛
//  هذه الشاشة للعرض فقط وتفتح من زر المزامنة في الشريط العلوي،
//  وإغلاقها لا يوقف شيئاً. أرقام حقيقية من المزامنة نفسها فقط.
//

import SwiftData
import SwiftUI

enum JULLSyncPhase: Equatable {
    case syncing
    case finished
    case failed(String)
    case idle
}

/// نصوص المزامنة بالعربية دائماً، مهما كانت لغة الجهاز.
enum JULLSyncText {
    static func stepTitle(_ step: SyncStep) -> String {
        switch step {
        case .authenticating: "تسجيل الدخول"
        case .movieCategories: "تصنيفات الأفلام"
        case .seriesCategories: "تصنيفات المسلسلات"
        case .liveCategories: "تصنيفات القنوات"
        case .movies: "الأفلام"
        case .series: "المسلسلات"
        case .liveStreams: "القنوات المباشرة"
        case .playlistDownload: "تنزيل القائمة"
        case .playlistImport: "استيراد المحتوى"
        case .directoryWalk: "فحص المجلدات"
        }
    }

    /// «54000 of 187467» ← «54,000 من 187,467» و«445 categories» ← «445 تصنيفاً».
    static func detail(_ raw: String) -> String {
        var text = raw
        let words: [(String, String)] = [
            (" categories", " تصنيفاً"), (" category", " تصنيف"),
            (" channels", " قناة"), (" channel", " قناة"),
            (" movies", " فيلماً"), (" movie", " فيلم"),
            (" series", " مسلسلاً"), (" episodes", " حلقة"), (" episode", " حلقة"),
            (" titles", " عنواناً"), (" title", " عنوان"),
            (" playlists", " اشتراكاً"), (" playlist", " اشتراك"),
            (" items", " عنصراً"), (" item", " عنصر"),
            (" of ", " من "),
        ]
        for (english, arabic) in words {
            text = text.replacingOccurrences(of: english, with: arabic)
        }
        // تجميع الأرقام الطويلة بفواصل للقراءة من بعيد.
        return text.split(separator: " ").map { part in
            if let number = Int(part), number >= 1000 {
                return number.formatted(.number.grouping(.automatic))
            }
            return String(part)
        }.joined(separator: " ")
    }

    static func line(_ progress: SyncProgress) -> String {
        guard let step = progress.currentStep else { return "جارية المزامنة…" }
        let detail = detail(progress.stepDetail)
        return detail.isEmpty ? stepTitle(step) : "\(stepTitle(step)) · \(detail)"
    }
}

struct JULLSyncThemeView: View {
    let progress: SyncProgress?
    let phase: JULLSyncPhase
    var jobName: String?
    var upNextNames: [String] = []
    var onClose: (() -> Void)?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @State private var posters: [URL] = []
    @State private var tipIndex = 0

    private static let tips = [
        "أيقونة المعلّق داخل شريط تحكم المشغّل: صورة من قناة وصوت معلّق عربي من أخرى.",
        "المزامنة تعمل في الخلفية: تصفّح وشاهد ما جاهز وهي تكمل عملها.",
        "البحث العربي ذكي: اكتب «الاهلي» وسيجد «الأهلي».",
        "اضغط مطولاً على أي فيلم أو مسلسل لإضافة وسومك الخاصة.",
        "بياناتك تنتقل من الآيفون إلى Apple TV بمسح رمز مشفّر داخل شبكتك.",
    ]

    var body: some View {
        Group {
            #if os(tvOS)
                HStack(alignment: .center, spacing: 72) {
                    heroColumn.frame(width: 520)
                    detailColumn.frame(maxWidth: 820, alignment: .leading)
                }
                .padding(.horizontal, 80)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            #else
                ScrollView {
                    VStack(spacing: 26) {
                        heroColumn
                        detailColumn
                    }
                    .padding(24)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            #endif
        }
        .background(background)
        .environment(\.layoutDirection, .rightToLeft)
        .task { await refreshPostersLoop() }
        .task { await rotateTips() }
        #if os(tvOS)
            .onExitCommand { onClose?() }
        #endif
    }

    private var background: some View {
        LinearGradient(
            colors: [Color(white: 0.10), Color.black],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    // MARK: Hero — clean ring, slogan, actions

    private var heroColumn: some View {
        VStack(spacing: 22) {
            ring
            VStack(spacing: 8) {
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .multilineTextAlignment(.center)
                if let jobName, !jobName.isEmpty {
                    Text(verbatim: jobName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
            }
            actions
        }
    }

    private var title: String {
        switch phase {
        case .syncing: "مزامنة مكتبتك"
        case .finished: "اكتملت المزامنة"
        case .failed: "تعذّرت المزامنة"
        case .idle: "مكتبتك محدّثة"
        }
    }

    private var subtitle: String {
        switch phase {
        case .syncing:
            progress.map { JULLSyncText.line($0) } ?? "جارية المزامنة…"
        case .finished: "كل شيء جاهز للمشاهدة"
        case let .failed(message): message
        case .idle: "لا مزامنة جارية الآن"
        }
    }

    private var ring: some View {
        ZStack {
            SyncProgressRing(fraction: ringFraction, lineWidth: 13)
                .foregroundStyle(ringTint)
            VStack(spacing: 8) {
                ringCentre
                if phase == .syncing {
                    Text("اربط الحزام جالسين نقلع ⚡️")
                        .font(.callout.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 44)
                }
            }
        }
        .frame(width: 300, height: 300)
        .accessibilityElement(children: .combine)
    }

    private var ringFraction: Double {
        phase == .syncing ? (progress?.overallFraction ?? 0) : 1
    }

    private var ringTint: Color {
        switch phase {
        case .syncing: .white
        case .finished, .idle: .green
        case .failed: .orange
        }
    }

    @ViewBuilder
    private var ringCentre: some View {
        switch phase {
        case .syncing:
            if let progress {
                progress.overallPercent
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        case .finished, .idle:
            Image(systemName: "checkmark")
                .font(.system(size: 72, weight: .bold))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark")
                .font(.system(size: 72, weight: .bold))
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 12) {
            switch phase {
            case .syncing:
                if let onClose {
                    Button("المتابعة في الخلفية") { onClose() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                if let onStop {
                    Button("إيقاف المزامنة", role: .destructive) { onStop() }
                        .buttonStyle(.bordered)
                }
                Text("تقدر تتصفح وتشاهد أثناء المزامنة، وإغلاق هذه الشاشة لا يوقفها.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            case .failed:
                if let onRetry {
                    Button("حاول مجدداً") { onRetry() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                if let onClose {
                    Button("إغلاق") { onClose() }
                        .buttonStyle(.bordered)
                }
            case .finished, .idle:
                if let onClose {
                    Button("تم") { onClose() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
    }

    // MARK: Details — steps, posters, tip

    private var detailColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let progress {
                stepsCard(progress)
            }
            if !upNextNames.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("التالي في الانتظار")
                        .font(.headline)
                    ForEach(upNextNames, id: \.self) { name in
                        Label {
                            Text(verbatim: name).lineLimit(1)
                        } icon: {
                            Image(systemName: "clock")
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if !posters.isEmpty {
                posterStrip
            }
            tipCard
        }
    }

    private func stepsCard(_ progress: SyncProgress) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(progress.steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 {
                    Divider().opacity(0.35)
                }
                HStack(spacing: 14) {
                    stepIcon(progress.state(for: step), step: step)
                        .frame(width: 34)
                    Text(JULLSyncText.stepTitle(step))
                        .font(.body.weight(progress.state(for: step) == .active ? .semibold : .regular))
                        .foregroundStyle(progress.state(for: step) == .pending ? .secondary : .primary)
                    Spacer(minLength: 12)
                    let detail = JULLSyncText.detail(progress.detail(for: step))
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 13)
                .padding(.horizontal, 18)
            }
        }
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder
    private func stepIcon(_ state: SyncStepState, step: SyncStep) -> some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.title3)
        case .active:
            ProgressView().controlSize(.small)
        case .pending:
            Image(systemName: step.systemImage)
                .foregroundStyle(.tertiary)
        }
    }

    private var posterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Array(posters.enumerated()), id: \.offset) { _, url in
                    CachedAsyncImage(url: url, maxPixelSize: 240) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            Rectangle().fill(Color.gray.opacity(0.25))
                        }
                    }
                    .frame(width: 104, height: 156)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, 4)
        }
        .animation(.easeOut(duration: 0.4), value: posters.count)
    }

    private var tipCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "lightbulb.fill")
                .foregroundStyle(.yellow)
            Text(verbatim: Self.tips[tipIndex % Self.tips.count])
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeInOut(duration: 0.4), value: tipIndex)
    }

    private func refreshPostersLoop() async {
        while !Task.isCancelled {
            refreshPosters()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func refreshPosters() {
        var descriptor = FetchDescriptor<Movie>(
            sortBy: [SortDescriptor(\.added, order: .reverse)]
        )
        descriptor.fetchLimit = 24
        let movies = (try? modelContext.fetch(descriptor)) ?? []
        let urls = movies.compactMap { URL(string: $0.streamIcon ?? "") }
        if urls != posters {
            posters = Array(urls.prefix(14))
        }
    }

    private func rotateTips() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(7))
            if Task.isCancelled { return }
            tipIndex += 1
        }
    }
}

/// ما يظهر داخل تبويب فارغ أثناء المزامنة: مختصر لا يحبس التصفح،
/// والتفاصيل الكاملة من زر المزامنة في الشريط العلوي.
struct JULLLiveSyncView: View {
    let progress: SyncProgress

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                SyncProgressRing(fraction: progress.overallFraction, lineWidth: 10)
                    .foregroundStyle(.white)
                VStack(spacing: 5) {
                    progress.overallPercent
                        .font(.title.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("اربط الحزام جالسين نقلع ⚡️")
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                }
            }
            .frame(width: 210, height: 210)

            Text("المزامنة تعمل في الخلفية")
                .font(.title2.weight(.bold))
            Text(JULLSyncText.line(progress))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("تصفّح التبويبات الأخرى أو شاهد ما جاهز، واضغط زر المزامنة في الشريط العلوي لعرض الثيم الكامل.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.layoutDirection, .rightToLeft)
    }
}
