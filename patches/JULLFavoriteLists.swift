//
//  JULLFavoriteLists.swift
//  JULL
//
//  قوائم مفضلة متعددة لقنوات البث المباشر بهوية JULL وبالعربية:
//  إنشاء قائمة جديدة أو من اقتراحات جاهزة، إضافة قناة لقائمة أو
//  أكثر بضغطة مطولة، تحرير/إعادة تسمية/حذف/ترتيب القوائم، تصفح
//  كل قائمة وتشغيل قنواتها، وإعادة تسمية مجلدات القنوات. الحفظ
//  محلي على الجهاز فيصمد بعد المزامنة. فكرة مستلهمة دون نسخ.
//

import Foundation
import Observation
import SwiftData
import SwiftUI

struct JULLFavoriteList: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var channelIDs: [String]
}

@MainActor
@Observable
final class JULLFavoriteListStore {
    static let shared = JULLFavoriteListStore()

    static let suggestions = [
        "أخبار", "رياضة", "ترفيه", "أفلام", "أسلوب حياة", "أطفال/عائلة",
    ]

    private static let listsKey = "jull.favoriteLists.v1"
    private static let categoryNamesKey = "jull.categoryNames.v1"

    private(set) var lists: [JULLFavoriteList] = []
    /// category id -> الاسم الذي اختاره المستخدم بدل اسم المزود.
    private(set) var categoryNames: [String: String] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.listsKey),
           let decoded = try? JSONDecoder().decode([JULLFavoriteList].self, from: data) {
            lists = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.categoryNamesKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            categoryNames = decoded
        }
    }

    // MARK: - Lists

    @discardableResult
    func createList(named raw: String) -> JULLFavoriteList? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { return nil }
        if let existing = lists.first(where: { $0.name == name }) { return existing }
        let list = JULLFavoriteList(id: UUID().uuidString, name: name, channelIDs: [])
        lists.append(list)
        saveLists()
        return list
    }

    func renameList(id: String, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40,
              let index = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[index].name = name
        saveLists()
    }

    func deleteList(id: String) {
        lists.removeAll { $0.id == id }
        saveLists()
    }

    func moveList(id: String, by offset: Int) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard lists.indices.contains(target) else { return }
        lists.swapAt(index, target)
        saveLists()
    }

    func list(id: String) -> JULLFavoriteList? {
        lists.first { $0.id == id }
    }

    func contains(channelID: String, in listID: String) -> Bool {
        list(id: listID)?.channelIDs.contains(channelID) == true
    }

    func toggle(channelID: String, in listID: String) {
        guard let index = lists.firstIndex(where: { $0.id == listID }) else { return }
        if let position = lists[index].channelIDs.firstIndex(of: channelID) {
            lists[index].channelIDs.remove(at: position)
        } else {
            lists[index].channelIDs.append(channelID)
        }
        saveLists()
    }

    func removeChannel(_ channelID: String, from listID: String) {
        guard let index = lists.firstIndex(where: { $0.id == listID }) else { return }
        lists[index].channelIDs.removeAll { $0 == channelID }
        saveLists()
    }

    func moveChannel(_ channelID: String, in listID: String, by offset: Int) {
        guard let index = lists.firstIndex(where: { $0.id == listID }),
              let position = lists[index].channelIDs.firstIndex(of: channelID) else { return }
        let target = position + offset
        guard lists[index].channelIDs.indices.contains(target) else { return }
        lists[index].channelIDs.swapAt(position, target)
        saveLists()
    }

    // MARK: - Category folder rename

    func displayName(forCategoryID id: String, fallback: String) -> String {
        categoryNames[id] ?? fallback
    }

    func renameCategory(id: String, to raw: String, original: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == original {
            categoryNames.removeValue(forKey: id)
        } else if name.count <= 60 {
            categoryNames[id] = name
        }
        if let data = try? JSONEncoder().encode(categoryNames) {
            UserDefaults.standard.set(data, forKey: Self.categoryNamesKey)
        }
    }

    private func saveLists() {
        if let data = try? JSONEncoder().encode(lists) {
            UserDefaults.standard.set(data, forKey: Self.listsKey)
        }
    }
}

// MARK: - Long-press menu modifier

/// قائمة الضغطة المطولة على قناة بث: الإجراءات الحالية كما هي،
/// مع «قوائم المفضلة…» تفتح منتقي القوائم. حالة العرض هنا لأن
/// قائمة السياق وحدها لا تحمل حالة.
struct JULLLiveChannelMenuModifier: ViewModifier {
    let stream: LiveStream
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    var onStartMultiView: (() -> Void)?
    var onRemoveFromRecents: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                FavoriteMenuItems.favorite(isFavorite: isFavorite, action: onToggleFavorite)
                Button {
                    // ورقة واحدة على مستوى التطبيق: ورقة لكل خلية قناة
                    // تجعل فتح المنتقي يعيد رسم الدليل الضخم فيعلّق.
                    NotificationCenter.default.post(
                        name: .jullShowFavoriteListPicker,
                        object: nil,
                        userInfo: ["channelID": stream.id, "channelName": stream.name]
                    )
                } label: {
                    Label("قوائم المفضلة…", systemImage: "list.star")
                }
                if let onStartMultiView {
                    FavoriteMenuItems.startMultiView(onStartMultiView)
                }
                FavoriteMenuItems.record(stream: stream)
                if let onRemoveFromRecents {
                    FavoriteMenuItems.removeFromRecents(onRemoveFromRecents)
                }
            }
    }
}

extension Notification.Name {
    static let jullShowFavoriteListPicker = Notification.Name("jull.showFavoriteListPicker")
}

private struct JULLFavoriteListPickerItem: Identifiable {
    let channelID: String
    let channelName: String
    var id: String { channelID }
}

/// عارض ورقة منتقي القوائم الوحيد، يُركّب مرة على جذر التطبيق.
struct JULLFavoriteListPickerPresenter: ViewModifier {
    @State private var item: JULLFavoriteListPickerItem?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .jullShowFavoriteListPicker)) { note in
                guard let id = note.userInfo?["channelID"] as? String,
                      let name = note.userInfo?["channelName"] as? String else { return }
                item = JULLFavoriteListPickerItem(channelID: id, channelName: name)
            }
            .sheet(item: $item) { item in
                JULLFavoriteListPickerView(channelID: item.channelID, channelName: item.channelName)
            }
    }
}

// MARK: - Picker (add channel to lists)

struct JULLFavoriteListPickerView: View {
    let channelID: String
    let channelName: String

    @Environment(\.dismiss) private var dismiss
    @State private var store = JULLFavoriteListStore.shared
    @State private var newName = ""
    @State private var showingManager = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("قوائم المفضلة")
                            .font(.largeTitle.weight(.bold))
                        Text(verbatim: channelName)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text("اختر قائمة أو أكثر لهذه القناة، وتُحفظ على جهازك وتصمد بعد المزامنة.")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }

                    if store.lists.isEmpty {
                        Text("لا قوائم بعد — أنشئ أول قائمة من الاقتراحات أو باسمك.")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(store.lists) { list in
                                listRow(list)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("اقتراحات جاهزة")
                            .font(.headline)
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(JULLFavoriteListStore.suggestions, id: \.self) { name in
                                Button {
                                    if let list = store.createList(named: name),
                                       !store.contains(channelID: channelID, in: list.id) {
                                        store.toggle(channelID: channelID, in: list.id)
                                    }
                                } label: {
                                    Label(name, systemImage: "plus")
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("قائمة جديدة")
                            .font(.headline)
                        HStack(spacing: 12) {
                            TextField("اسم القائمة", text: $newName)
                                .textFieldStyle(.plain)
                            Button("إنشاء وإضافة") { createAndAdd() }
                                .buttonStyle(.borderedProminent)
                                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    Button {
                        showingManager = true
                    } label: {
                        Label("إدارة القوائم والمجلدات", systemImage: "folder")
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
            .sheet(isPresented: $showingManager) {
                JULLFavoriteListsManagerView()
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func listRow(_ list: JULLFavoriteList) -> some View {
        let selected = store.contains(channelID: channelID, in: list.id)
        return Button {
            store.toggle(channelID: channelID, in: list.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? .green : .secondary)
                Text(verbatim: list.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(list.channelIDs.count) قناة")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                selected ? Color.white.opacity(0.20) : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func createAndAdd() {
        if let list = store.createList(named: newName),
           !store.contains(channelID: channelID, in: list.id) {
            store.toggle(channelID: channelID, in: list.id)
        }
        newName = ""
    }
}

// MARK: - Manager (create / rename / delete / reorder / browse)

struct JULLFavoriteListsManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = JULLFavoriteListStore.shared
    @State private var newName = ""
    @State private var renamingList: JULLFavoriteList?
    @State private var renameText = ""
    @State private var deletingList: JULLFavoriteList?
    @Environment(\.modelContext) private var modelContext
    @State private var liveCategories: [Category] = []
    @State private var renamingCategory: Category?
    @State private var categoryRenameText = ""
    @State private var categorySearch = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("قوائم المفضلة")
                        .font(.largeTitle.weight(.bold))

                    if store.lists.isEmpty {
                        Text("لا قوائم بعد — أنشئ أول قائمة من الاقتراحات أو باسمك، ثم اضغط مطولاً على أي قناة وأضفها.")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(store.lists) { list in
                                managerRow(list)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("اقتراحات جاهزة")
                            .font(.headline)
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(JULLFavoriteListStore.suggestions, id: \.self) { name in
                                Button {
                                    store.createList(named: name)
                                } label: {
                                    Label(name, systemImage: "plus")
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(.bordered)
                                .disabled(store.lists.contains { $0.name == name })
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("مجلد / قائمة جديدة")
                            .font(.headline)
                        HStack(spacing: 12) {
                            TextField("اسم المجلد", text: $newName)
                                .textFieldStyle(.plain)
                            Button("إنشاء") {
                                store.createList(named: newName)
                                newName = ""
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    categoryRenameSection
                }
                .padding(28)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .background(Color.black.opacity(0.92).ignoresSafeArea())
            .navigationDestination(for: String.self) { listID in
                JULLFavoriteListBrowseView(listID: listID)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .alert("إعادة تسمية القائمة", isPresented: renamingBinding) {
                TextField("اسم القائمة", text: $renameText)
                Button("حفظ") {
                    if let renamingList {
                        store.renameList(id: renamingList.id, to: renameText)
                    }
                    renamingList = nil
                }
                Button("إلغاء", role: .cancel) { renamingList = nil }
            }
            .alert("حذف القائمة؟", isPresented: deletingBinding) {
                Button("حذف", role: .destructive) {
                    if let deletingList {
                        store.deleteList(id: deletingList.id)
                    }
                    deletingList = nil
                }
                Button("إلغاء", role: .cancel) { deletingList = nil }
            } message: {
                Text("تُحذف القائمة وحدها، والقنوات تبقى في اشتراكك.")
            }
            .alert("إعادة تسمية المجلد", isPresented: categoryRenamingBinding) {
                TextField("اسم المجلد", text: $categoryRenameText)
                Button("حفظ") {
                    if let renamingCategory {
                        store.renameCategory(
                            id: renamingCategory.id,
                            to: categoryRenameText,
                            original: renamingCategory.name
                        )
                    }
                    renamingCategory = nil
                }
                Button("إلغاء", role: .cancel) { renamingCategory = nil }
            } message: {
                Text("اتركه فارغاً أو باسم المزود للرجوع للاسم الأصلي. يُحفظ على جهازك ويصمد بعد المزامنة.")
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .task {
            // جلب مقيد مرة واحدة: @Query بلا قيد على كل مجلدات
            // البث يعلّق المدير مع مكتبة ضخمة؛ البحث يصفّي الذاكرة.
            var descriptor = FetchDescriptor<Category>(
                predicate: #Predicate { $0.typeRaw == "live" && $0.isHidden == false },
                sortBy: [SortDescriptor(\.sortOrder)]
            )
            descriptor.fetchLimit = 2000
            liveCategories = (try? modelContext.fetch(descriptor)) ?? []
        }
    }

    private var renamingBinding: Binding<Bool> {
        Binding(get: { renamingList != nil }, set: { if !$0 { renamingList = nil } })
    }

    private var deletingBinding: Binding<Bool> {
        Binding(get: { deletingList != nil }, set: { if !$0 { deletingList = nil } })
    }

    private var categoryRenamingBinding: Binding<Bool> {
        Binding(get: { renamingCategory != nil }, set: { if !$0 { renamingCategory = nil } })
    }

    private func managerRow(_ list: JULLFavoriteList) -> some View {
        HStack(spacing: 10) {
            NavigationLink(value: list.id) {
                HStack(spacing: 12) {
                    Image(systemName: "list.star")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: list.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text("\(list.channelIDs.count) قناة")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            Button {
                store.moveList(id: list.id, by: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .accessibilityLabel("نقل القائمة لأعلى")
            Button {
                store.moveList(id: list.id, by: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .accessibilityLabel("نقل القائمة لأسفل")
            Button {
                renameText = list.name
                renamingList = list
            } label: {
                Image(systemName: "pencil")
            }
            .accessibilityLabel("إعادة تسمية القائمة")
            Button(role: .destructive) {
                deletingList = list
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("حذف القائمة")
        }
        .buttonStyle(.bordered)
    }

    private var categoryRenameSection: some View {
        let query = categorySearch.trimmingCharacters(in: .whitespaces)
        let shown = liveCategories
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.sortOrder < $1.sortOrder }
            .prefix(80)
        return VStack(alignment: .leading, spacing: 12) {
            Text("إعادة تسمية مجلدات القنوات")
                .font(.headline)
            TextField("ابحث عن مجلد", text: $categorySearch)
                .textFieldStyle(.plain)
            if shown.isEmpty {
                Text("لا مجلدات مطابقة.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(shown), id: \.id) { category in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: store.displayName(
                                    forCategoryID: category.id,
                                    fallback: category.name
                                ))
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                                if store.categoryNames[category.id] != nil {
                                    Text(verbatim: category.name)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Button {
                                categoryRenameText = store.displayName(
                                    forCategoryID: category.id,
                                    fallback: category.name
                                )
                                renamingCategory = category
                            } label: {
                                Label("إعادة تسمية", systemImage: "pencil")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(
                            Color.white.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Browse one list

struct JULLFavoriteListBrowseView: View {
    let listID: String

    @Environment(\.modelContext) private var modelContext
    @Query private var playlists: [Playlist]
    @State private var store = JULLFavoriteListStore.shared
    @State private var channels: [LiveStream] = []
    @State private var playingMedia: PlayableMedia?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(verbatim: store.list(id: listID)?.name ?? "قائمة المفضلة")
                    .font(.largeTitle.weight(.bold))

                if channels.isEmpty {
                    ContentUnavailableView {
                        Label("القائمة فارغة", systemImage: "list.star")
                    } description: {
                        Text("اضغط مطولاً على أي قناة بث واختر «قوائم المفضلة» لإضافتها هنا.")
                    }
                    .padding(.top, 40)
                } else {
                    VStack(spacing: 10) {
                        ForEach(channels, id: \.id) { channel in
                            channelRow(channel)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(Color.black.opacity(0.92).ignoresSafeArea())
        .environment(\.layoutDirection, .rightToLeft)
        .task(id: store.list(id: listID)?.channelIDs ?? []) { reload() }
        #if os(iOS) || os(tvOS)
        .fullScreenCover(item: $playingMedia) { media in
            FullScreenPlayerView(media: media)
        }
        #endif
    }

    private func channelRow(_ channel: LiveStream) -> some View {
        HStack(spacing: 10) {
            Button {
                if let media = PlayableMedia.from(stream: channel, ownedByOneOf: playlists) {
                    playingMedia = media
                }
            } label: {
                HStack(spacing: 14) {
                    CachedAsyncImage(url: URL(string: channel.streamIcon ?? ""), maxPixelSize: 160) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().aspectRatio(contentMode: .fit)
                        default:
                            Image(systemName: "tv")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 72, height: 48)
                    Text(verbatim: channel.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            Button {
                store.moveChannel(channel.id, in: listID, by: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .accessibilityLabel("نقل القناة لأعلى")
            Button {
                store.moveChannel(channel.id, in: listID, by: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .accessibilityLabel("نقل القناة لأسفل")
            Button(role: .destructive) {
                store.removeChannel(channel.id, from: listID)
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("إزالة القناة من القائمة")
        }
        .buttonStyle(.bordered)
    }

    private func reload() {
        let ids = store.list(id: listID)?.channelIDs ?? []
        guard !ids.isEmpty else {
            channels = []
            return
        }
        let fetched = (try? modelContext.fetch(FetchDescriptor<LiveStream>(
            predicate: #Predicate { ids.contains($0.id) }
        ))) ?? []
        let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        channels = ids.compactMap { byID[$0] }
    }
}
