//
//  APIKeysSettingsView.swift
//  JULL
//
//  User-entered API keys, stored only in this device's UserDefaults.
//  Each person who installs JULL enters their own keys here; nothing is
//  baked into the build. A saved key takes precedence over any value
//  injected into Info.plist at build time.
//

import Foundation
import SwiftUI

/// Resolves an API credential: the user's saved value first, then the
/// build-time Info.plist value (which may be absent or unsubstituted).
enum JULLAPIKeys {
    static func storageKey(for infoKey: String) -> String {
        "jull.apiKeys.\(infoKey)"
    }

    static func savedValue(for infoKey: String) -> String? {
        let raw = UserDefaults.standard.string(forKey: storageKey(for: infoKey))
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func resolved(for infoKey: String) -> String? {
        if let saved = savedValue(for: infoKey) {
            return saved
        }
        let raw = Bundle.main.object(forInfoDictionaryKey: infoKey) as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty, !trimmed.hasPrefix("$(") else { return nil }
        return trimmed
    }

    static func save(_ value: String, for infoKey: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: storageKey(for: infoKey))
        } else {
            UserDefaults.standard.set(trimmed, forKey: storageKey(for: infoKey))
        }
    }
}

private struct APIKeyField: Identifiable {
    let infoKey: String
    let title: String
    let hint: String

    var id: String { infoKey }
}

private enum APIKeyTestStatus {
    case idle
    case testing
    case success
    case failure(String)
}

struct APIKeysSettingsView: View {
    private static let fields: [APIKeyField] = [
        APIKeyField(infoKey: "TMDBAccessToken", title: "TMDB Access Token", hint: "بيانات الأفلام والصور والمقاطع الدعائية"),
        APIKeyField(infoKey: "MDBListAPIKey", title: "MDBList API Key", hint: "تقييمات IMDb وRotten Tomatoes وTrakt وغيرها"),
        APIKeyField(infoKey: "TraktClientID", title: "Trakt Client ID", hint: "مزامنة Trakt"),
        APIKeyField(infoKey: "TraktClientSecret", title: "Trakt Client Secret", hint: "مزامنة Trakt"),
        APIKeyField(infoKey: "SimklClientID", title: "Simkl Client ID", hint: "مزامنة Simkl"),
        APIKeyField(infoKey: "SimklClientSecret", title: "Simkl Client Secret", hint: "اختياري، لمزامنة Simkl"),
        APIKeyField(infoKey: "MDBListClientID", title: "MDBList Client ID", hint: "مزامنة MDBList وقائمة المشاهدة"),
        APIKeyField(infoKey: "OpenSubtitlesAPIKey", title: "OpenSubtitles API Key", hint: "بحث الترجمات"),
    ]

    @State private var values: [String: String] = [:]
    @State private var savedMessage = false
    @State private var tmdbStatus: APIKeyTestStatus = .idle
    @State private var mdblistStatus: APIKeyTestStatus = .idle

    var body: some View {
        #if os(tvOS)
            ScrollView {
                content
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(.vertical, 24)
            }
            .onAppear(perform: load)
        #else
            List {
                Section {
                    content
                } footer: {
                    Text(verbatim: "تُحفظ المفاتيح على هذا الجهاز فقط ولا تغادره. بعد الحفظ أعد فتح التطبيق لتفعيل كل الميزات.")
                }
            }
            .navigationTitle(Text(verbatim: "مفاتيح API"))
            .onAppear(perform: load)
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            #if os(tvOS)
                Text(verbatim: "مفاتيح API")
                    .font(.largeTitle.bold())
                Text(verbatim: "تُحفظ المفاتيح على هذا الجهاز فقط ولا تغادره. بعد الحفظ أعد فتح التطبيق لتفعيل كل الميزات.")
                    .foregroundStyle(.secondary)
            #endif

            ForEach(Self.fields) { field in
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: field.title)
                        .font(.headline)
                    Text(verbatim: field.hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    keyField(for: field)
                }
            }

            HStack(spacing: 16) {
                Button {
                    saveAll()
                } label: {
                    Text(verbatim: "حفظ المفاتيح")
                }

                Button(role: .destructive) {
                    clearAll()
                } label: {
                    Text(verbatim: "مسح الكل")
                }
            }

            if savedMessage {
                Label {
                    Text(verbatim: "تم الحفظ. أعد فتح التطبيق لتفعيل الميزات.")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Button {
                    Task { await testKeys() }
                } label: {
                    Text(verbatim: "اختبار المفاتيح")
                }
                statusRow(title: "TMDB", status: tmdbStatus)
                statusRow(title: "MDBList", status: mdblistStatus)
            }
        }
    }

    @ViewBuilder
    private func keyField(for field: APIKeyField) -> some View {
        let binding = Binding<String>(
            get: { values[field.infoKey] ?? "" },
            set: { values[field.infoKey] = $0 }
        )
        #if os(tvOS)
            TextField(field.title, text: binding)
                .textFieldStyle(.plain)
                .padding(14)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        #else
            SecureField(field.title, text: binding)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #endif
    }

    @ViewBuilder
    private func statusRow(title: String, status: APIKeyTestStatus) -> some View {
        HStack(spacing: 10) {
            switch status {
            case .idle:
                Image(systemName: "circle.dashed")
                    .foregroundStyle(.secondary)
                Text(verbatim: "\(title): لم يُختبر بعد")
                    .foregroundStyle(.secondary)
            case .testing:
                ProgressView()
                Text(verbatim: "\(title): جاري الاختبار…")
            case .success:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(verbatim: "\(title): يعمل ✓")
            case .failure(let message):
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
                Text(verbatim: "\(title): \(message)")
                    .foregroundStyle(.red)
            }
        }
    }

    private func load() {
        for field in Self.fields {
            values[field.infoKey] = JULLAPIKeys.savedValue(for: field.infoKey) ?? ""
        }
    }

    private func saveAll() {
        for field in Self.fields {
            JULLAPIKeys.save(values[field.infoKey] ?? "", for: field.infoKey)
        }
        savedMessage = true
    }

    private func clearAll() {
        for field in Self.fields {
            JULLAPIKeys.save("", for: field.infoKey)
            values[field.infoKey] = ""
        }
        savedMessage = false
        tmdbStatus = .idle
        mdblistStatus = .idle
    }

    private func testKeys() async {
        saveAll()
        tmdbStatus = .testing
        mdblistStatus = .testing
        async let tmdb = testTMDB()
        async let mdblist = testMDBList()
        tmdbStatus = await tmdb
        mdblistStatus = await mdblist
    }

    private func testTMDB() async -> APIKeyTestStatus {
        guard let token = JULLAPIKeys.resolved(for: "TMDBAccessToken") else {
            return .failure("لا يوجد مفتاح")
        }
        guard let url = URL(string: "https://api.themoviedb.org/3/authentication") else {
            return .failure("رابط غير صالح")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return await perform(request)
    }

    private func testMDBList() async -> APIKeyTestStatus {
        guard let key = JULLAPIKeys.resolved(for: "MDBListAPIKey") else {
            return .failure("لا يوجد مفتاح")
        }
        var components = URLComponents(string: "https://api.mdblist.com/user")
        components?.queryItems = [URLQueryItem(name: "apikey", value: key)]
        guard let url = components?.url else {
            return .failure("رابط غير صالح")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return await perform(request)
    }

    private func perform(_ request: URLRequest) async -> APIKeyTestStatus {
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure("رد غير متوقع")
            }
            switch http.statusCode {
            case 200 ... 299:
                return .success
            case 401, 403:
                return .failure("المفتاح مرفوض (\(http.statusCode))")
            default:
                return .failure("خطأ من الخادم (\(http.statusCode))")
            }
        } catch {
            return .failure("تعذر الاتصال")
        }
    }
}
