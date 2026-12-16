//
//  JULLSyncExperience.swift
//  JULL
//
//  Live sync experience: honest stage progress with real counters from
//  the sync itself, posters appearing as titles land, short tips about
//  the commentator / sync studio / Arabic search, and a safe cancel
//  that keeps whatever already arrived. No invented numbers, no modal
//  trap — browsing what is ready stays one tab away.
//

import SwiftData
import SwiftUI

struct JULLLiveSyncView: View {
    let progress: SyncProgress

    @Environment(AutoSyncQueue.self) private var queue: AutoSyncQueue?
    @Environment(\.modelContext) private var modelContext
    @State private var posters: [URL] = []
    @State private var tipIndex = 0

    private static let tips = [
        "أيقونة المعلّق داخل شريط تحكم المشغّل: صورة من قناة وصوت معلّق عربي من أخرى.",
        "استوديو المزامنة يبقي المباراة ظاهرة أثناء ضبط فرق التوقيت بدقة ٠٫١ ثانية.",
        "البحث العربي ذكي: اكتب «الاهلي» وسيجد «الأهلي».",
        "قنوات HDR وDolby Atmos تبدأ تلقائياً بمشغّل Apple حتى لا يضيعا.",
        "بياناتك تنتقل من الآيفون إلى Apple TV بمسح رمز مشفّر داخل شبكتك.",
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header
                if !posters.isEmpty {
                    posterStrip
                }
                stepsList
                tipCard
                actions
            }
            .padding(24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .task { await refreshPostersLoop() }
        .task { await rotateTips() }
    }

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                SyncProgressRing(fraction: progress.overallFraction, lineWidth: 9)
                    .foregroundStyle(.white)
                progress.overallPercent
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .frame(width: 110, height: 110)

            Text("مزامنة مكتبتك")
                .font(.title.weight(.bold))
            SyncStepLine(progress: progress)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("العناوين تظهر هنا أولاً بأول، وتقدر تتصفح ما جاهز من التبويبات الأخرى.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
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
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 4)
        }
        .animation(.easeOut(duration: 0.4), value: posters.count)
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(progress.steps) { step in
                HStack(spacing: 12) {
                    stepIcon(step)
                    Text(step.title)
                        .foregroundStyle(progress.state(for: step) == .pending ? .secondary : .primary)
                    Spacer()
                    let detail = progress.detail(for: step)
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func stepIcon(_ step: SyncStep) -> some View {
        switch progress.state(for: step) {
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .active:
            ProgressView().controlSize(.small)
        case .pending:
            Image(systemName: step.systemImage).foregroundStyle(.secondary)
        }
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

    private var actions: some View {
        Button(role: .destructive) {
            queue?.stopRunning()
        } label: {
            Text("إيقاف المزامنة")
        }
        .buttonStyle(.bordered)
    }

    // MARK: Live posters (real library rows, refreshed gently)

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
