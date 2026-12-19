//
//  JULLTags.swift
//  JULL
//
//  وسوم الأفلام والمسلسلات بهوية JULL وبالعربية: وسوم جاهزة وإضافة
//  وسم جديد، اختيار متعدد بعلامات واضحة، حفظ محلي على الجهاز فقط،
//  وعرض/تصفية العناوين حسب الوسم. فكرة مستلهمة دون نسخ أي تطبيق.
//

import Foundation
import Observation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class JULLTagStore {
    static let shared = JULLTagStore()

    static let presets = [
        "4K/HDR", "وثائقي", "تقييم عالٍ", "أطفال", "موسيقى",
        "لازم أشوفه", "جديد", "إعادة مشاهدة", "رياضة", "خالد",
    ]

    private static let mapKey = "jull.tags.map.v1"
    private static let customKey = "jull.tags.custom.v1"

    /// titleKey ("movie:<id>" / "series:<id>") -> tags
    private(set) var map: [String: [String]] = [:]
    private(set) var customTags: [String] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.mapKey),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            map = decoded
        }
        customTags = UserDefaults.standard.stringArray(forKey: Self.customKey) ?? []
    }

    var allTags: [String] {
        Self.presets + customTags.filter { !Self.presets.contains($0) }
    }

    func tags(for key: String) -> [String] {
        map[key] ?? []
    }

    func isTagged(_ key: String, with tag: String) -> Bool {
        tags(for: key).contains(tag)
    }

    func toggle(_ tag: String, for key: String) {
        var current = tags(for: key)
        if let index = current.firstIndex(of: tag) {
            current.remove(at: index)
        } else {
            current.append(tag)
        }
        if current.isEmpty {
            map.removeValue(forKey: key)
        } else {
            map[key] = current
        }
        save()
    }

    @discardableResult
    func addCustomTag(_ raw: String) -> String? {
        let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, tag.count <= 30 else { return nil }
        if !allTags.contains(tag) {
            customTags.append(tag)
            UserDefaults.standard.set(customTags, forKey: Self.customKey)
        }
        return tag
    }

    func deleteCustomTag(_ tag: String) {
        customTags.removeAll { $0 == tag }
        UserDefaults.standard.set(customTags, forKey: Self.customKey)
        for key in map.keys where map[key]?.contains(tag) == true {
            map[key]?.removeAll { $0 == tag }
            if map[key]?.isEmpty == true { map.removeValue(forKey: key) }
        }
        save()
    }

    /// Every tag actually in use, with its title count, presets first.
    func usedTags() -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for tags in map.values {
            for tag in tags { counts[tag, default: 0] += 1 }
        }
        return allTags.compactMap { tag in
            counts[tag].map { (tag: tag, count: $0) }
        }
    }

    func keys(with tag: String?) -> [String] {
        guard let tag else { return Array(map.keys) }
        return map.filter { $0.value.contains(tag) }.map(\.key)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: Self.mapKey)
        }
    }
}

// MARK: - Tag chips row (detail screens)

/// صف وسوم العنوان مع زر فتح المنتقي، يظهر في شاشات التفاصيل.
struct JULLTagChipsRow: View {
    let titleKey: String
    let title: String

    @State private var store = JULLTagStore.shared
    @State private var showingPicker = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                showingPicker = true
            } label: {
                Label("الوسوم", systemImage: "tag")
            }
            .buttonStyle(.bordered)

            ForEach(store.tags(for: titleKey), id: \.self) { tag in
                Text(tag)
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .sheet(isPresented: $showingPicker) {
            JULLTagPickerView(titleKey: titleKey, title: title)
        }
    }
}

// MARK: - Picker

struct JULLTagPickerView: View {
    let titleKey: String
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var store = JULLTagStore.shared
    @State private var newTag = ""
    @State private var showingTagged = false

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("وسوم العنوان")
                            .font(.largeTitle.weight(.bold))
                        Text(verbatim: title)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text("اختر وسماً أو أكثر، وتُحفظ على جهازك فقط.")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(store.allTags, id: \.self) { tag in
                            tagChip(tag)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("وسم جديد")
                            .font(.headline)
                        HStack(spacing: 12) {
                            TextField("اسم الوسم", text: $newTag)
                                .textFieldStyle(.plain)
                            Button("إضافة") { addNewTag() }
                                .buttonStyle(.borderedProminent)
                                .disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    Button {
                        showingTagged = true
                    } label: {
                        Label("عرض كل العناوين الموسومة", systemImage: "tag.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(28)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .background(Color.black.opacity(0.92).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .sheet(isPresented: $showingTagged) {
                JULLTaggedTitlesView()
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func tagChip(_ tag: String) -> some View {
        let selected = store.isTagged(titleKey, with: tag)
        return Button {
            store.toggle(tag, for: titleKey)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? .green : .secondary)
                Text(tag)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                selected ? Color.white.opacity(0.20) : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? Color.white.opacity(0.65) : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            if store.customTags.contains(tag) {
                Button(role: .destructive) {
                    store.deleteCustomTag(tag)
                } label: {
                    Label("حذف الوسم", systemImage: "trash")
                }
            }
        }
        .accessibilityLabel(selected ? "\(tag)، مختار" : tag)
    }

    private func addNewTag() {
        if let tag = store.addCustomTag(newTag) {
            if !store.isTagged(titleKey, with: tag) {
                store.toggle(tag, for: titleKey)
            }
            newTag = ""
        }
    }
}

// MARK: - Browse / filter by tag

struct JULLTaggedTitlesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var store = JULLTagStore.shared
    @State private var selectedTag: String?
    @State private var movies: [Movie] = []
    @State private var series: [Series] = []

    private let columns = [GridItem(.adaptive(minimum: PosterCardMetrics.gridMinimum), spacing: PosterCardMetrics.gridSpacing)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("وسومي")
                        .font(.largeTitle.weight(.bold))

                    filterChips

                    if movies.isEmpty && series.isEmpty {
                        ContentUnavailableView {
                            Label("لا عناوين موسومة بعد", systemImage: "tag")
                        } description: {
                            Text("اضغط مطولاً على أي فيلم أو مسلسل واختر «الوسوم» لتبدأ.")
                        }
                        .padding(.top, 40)
                    } else {
                        LazyVGrid(columns: columns, spacing: PosterCardMetrics.gridSpacing) {
                            ForEach(movies) { movie in
                                NavigationLink(value: movie) {
                                    posterCard(name: movie.name, icon: movie.streamIcon)
                                }
                                .posterCardButtonStyle()
                            }
                            ForEach(series) { show in
                                NavigationLink(value: show) {
                                    posterCard(name: show.name, icon: show.cover)
                                }
                                .posterCardButtonStyle()
                            }
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.black.opacity(0.92).ignoresSafeArea())
            .navigationDestination(for: Movie.self) { movie in
                MovieDetailView(movie: movie)
            }
            .navigationDestination(for: Series.self) { show in
                SeriesDetailView(series: show)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .task(id: selectedTag) { reload() }
        .onChange(of: store.map) { _, _ in reload() }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                filterChip(title: "الكل", tag: nil)
                ForEach(store.usedTags(), id: \.tag) { entry in
                    filterChip(title: "\(entry.tag) · \(entry.count)", tag: entry.tag)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func filterChip(title: String, tag: String?) -> some View {
        let selected = selectedTag == tag
        return Button {
            selectedTag = tag
        } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    selected ? Color.white : Color.white.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(selected ? .black : .primary)
        }
        .buttonStyle(.plain)
    }

    private func posterCard(name: String, icon: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CachedAsyncImage(url: URL(string: icon ?? ""), maxPixelSize: 320) { phase in
                switch phase {
                case let .success(image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle().fill(Color.gray.opacity(0.25))
                        .overlay {
                            Image(systemName: "film")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .posterArtworkFrame(fillsWidth: true)
            .clipShape(RoundedRectangle(cornerRadius: PosterCardMetrics.cornerRadius, style: .continuous))

            Text(verbatim: name)
                .font(PosterCardMetrics.titleFont)
                .lineLimit(2, reservesSpace: true)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .posterTitleFrame(fillsWidth: true)
        }
    }

    private func reload() {
        let keys = store.keys(with: selectedTag)
        let movieIDs = keys.filter { $0.hasPrefix("movie:") }.map { String($0.dropFirst(6)) }
        let seriesIDs = keys.filter { $0.hasPrefix("series:") }.map { String($0.dropFirst(7)) }
        movies = movieIDs.isEmpty ? [] :
            (try? modelContext.fetch(FetchDescriptor<Movie>(
                predicate: #Predicate { movieIDs.contains($0.id) }
            ))) ?? []
        series = seriesIDs.isEmpty ? [] :
            (try? modelContext.fetch(FetchDescriptor<Series>(
                predicate: #Predicate { seriesIDs.contains($0.id) }
            ))) ?? []
    }
}

// MARK: - Long-press menu modifier

/// قائمة الضغطة المطولة على البطاقة: المفضلة والإجراءات الحالية
/// كما هي، مع «الوسوم…» تفتح المنتقي. حالة العرض هنا لأن قائمة
/// السياق وحدها لا تحمل حالة.
struct JULLMediaMenuModifier: ViewModifier {
    let isFavorite: () -> Bool
    let onToggleFavorite: () -> Void
    var onRemoveFromRecents: (() -> Void)?
    var onVote: ((RecommendationVote) -> Void)?
    var tagKey: (() -> (key: String, title: String)?)?

    @State private var pickerTarget: (key: String, title: String)?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                FavoriteMenuItems.favorite(isFavorite: isFavorite()) {
                    onToggleFavorite()
                }
                if let onVote {
                    Button {
                        onVote(.upvote)
                    } label: {
                        Label("More Like This", systemImage: "hand.thumbsup")
                    }
                    Button(role: .destructive) {
                        onVote(.downvote)
                    } label: {
                        Label("Not Interested", systemImage: "hand.thumbsdown")
                    }
                }
                if let tagKey, let target = tagKey() {
                    Button {
                        pickerTarget = target
                    } label: {
                        Label("الوسوم…", systemImage: "tag")
                    }
                }
                if let onRemoveFromRecents {
                    FavoriteMenuItems.removeFromRecents(onRemoveFromRecents)
                }
            }
            .sheet(item: Binding(
                get: { pickerTarget.map { JULLTagTarget(key: $0.key, title: $0.title) } },
                set: { pickerTarget = $0.map { (key: $0.key, title: $0.title) } }
            )) { target in
                JULLTagPickerView(titleKey: target.key, title: target.title)
            }
    }
}

private struct JULLTagTarget: Identifiable {
    let key: String
    let title: String
    var id: String { key }
}
