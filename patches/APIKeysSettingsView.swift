//
//  APIKeysSettingsView.swift
//  JULL
//
//  User-entered API keys, stored only in this device's UserDefaults.
//  Each person who installs JULL enters their own keys here; nothing is
//  baked into the build. A saved key takes precedence over any value
//  injected into Info.plist at build time.
//
//  Input reliability rules (learned the hard way — a typed key once
//  vanished and "save" then wiped storage while claiming success):
//  * Every field has its own @State, loaded once at init. Nothing ever
//    reloads the fields from storage while the screen is alive, so a
//    re-appearance can never overwrite what the user just typed/pasted.
//  * Edits auto-save (debounced) in addition to the explicit save button,
//    and each field shows a saved indicator (dots + character count).
//  * An untouched empty field never deletes a saved key. Only an explicit
//    edit/clear of that field, or "clear all", removes a stored value.
//  * The connection test uses the values currently in the fields (saved
//    first), not a blind re-read of storage.
//

import Foundation
import SwiftData
import SwiftUI
#if os(iOS)
    import UIKit
#endif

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

private enum APIKeyTestStatus: Equatable {
    case idle
    case testing
    case success
    case failure(String)
}

struct APIKeysSettingsView: View {
    private static let fields: [APIKeyField] = [
        APIKeyField(infoKey: "TMDBAccessToken", title: "TMDB Access Token", hint: "بيانات الأفلام والصور والمقاطع الدعائية"),
        APIKeyField(infoKey: "MDBListAPIKey", title: "MDBList API Key", hint: "تقييمات IMDb وRotten Tomatoes وTrakt وغيرها"),
        APIKeyField(infoKey: "TraktClientID", title: "Trakt Client ID", hint: "لربط حساب Trakt الرسمي"),
        APIKeyField(infoKey: "TraktClientSecret", title: "Trakt Client Secret", hint: "اختياري، التطبيقات الجديدة لا تحتاجه"),
        APIKeyField(infoKey: "SimklClientID", title: "Simkl Client ID", hint: "مزامنة Simkl"),
        APIKeyField(infoKey: "SimklClientSecret", title: "Simkl Client Secret", hint: "اختياري، لمزامنة Simkl"),
        APIKeyField(infoKey: "MDBListClientID", title: "MDBList Client ID", hint: "مزامنة MDBList وقائمة المشاهدة"),
        APIKeyField(infoKey: "OpenSubtitlesAPIKey", title: "OpenSubtitles API Key", hint: "بحث الترجمات"),
    ]

    // One @State per field — never a dictionary behind a computed binding.
    @State private var tmdbAccessToken: String
    @State private var mdblistAPIKey: String
    @State private var traktClientID: String
    @State private var traktClientSecret: String
    @State private var simklClientID: String
    @State private var simklClientSecret: String
    @State private var mdblistClientID: String
    @State private var openSubtitlesAPIKey: String

    /// What is currently persisted per field, for the saved indicator.
    @State private var savedSnapshot: [String: String]
    /// Fields the user actually edited on this screen. Only these (or
    /// non-empty fields) are written by a bulk save, so an empty field
    /// can never wipe a stored key.
    @State private var touchedFields: Set<String> = []
    @State private var revealedFields: Set<String> = []
    @State private var autosaveTasks: [String: Task<Void, Never>] = [:]

    @State private var savedMessage = false
    @State private var showAdvancedKeys = false

    /// Shown by default; everything else folds into the advanced section.
    private static var primaryFields: [APIKeyField] {
        fields.filter { ["TMDBAccessToken", "MDBListAPIKey", "OpenSubtitlesAPIKey"].contains($0.infoKey) }
    }

    private static var advancedFields: [APIKeyField] {
        fields.filter { !primaryFields.map(\.infoKey).contains($0.infoKey) }
    }
    @State private var pasteMessage: String?
    @State private var tmdbStatus: APIKeyTestStatus = .idle
    @State private var mdblistStatus: APIKeyTestStatus = .idle

    @State private var trakt = TraktService.shared
    @State private var traktMessage: String?
    @State private var autoOpenedTraktCode: String?
    @Environment(\.openURL) private var openURL
    @Query private var playlists: [Playlist]

    init() {
        // Loaded exactly once, when the screen's state is first created.
        // @State ignores these initial values on later re-renders and
        // re-appearances, so typed/pasted text is never overwritten.
        _tmdbAccessToken = State(initialValue: Self.saved("TMDBAccessToken"))
        _mdblistAPIKey = State(initialValue: Self.saved("MDBListAPIKey"))
        _traktClientID = State(initialValue: Self.saved("TraktClientID"))
        _traktClientSecret = State(initialValue: Self.saved("TraktClientSecret"))
        _simklClientID = State(initialValue: Self.saved("SimklClientID"))
        _simklClientSecret = State(initialValue: Self.saved("SimklClientSecret"))
        _mdblistClientID = State(initialValue: Self.saved("MDBListClientID"))
        _openSubtitlesAPIKey = State(initialValue: Self.saved("OpenSubtitlesAPIKey"))
        _savedSnapshot = State(
            initialValue: Dictionary(
                uniqueKeysWithValues: Self.fields.map { ($0.infoKey, Self.saved($0.infoKey)) }
            )
        )
    }

    private static func saved(_ infoKey: String) -> String {
        JULLAPIKeys.savedValue(for: infoKey) ?? ""
    }

    var body: some View {
        Group {
            #if os(tvOS)
                ScrollView {
                    content
                        .frame(maxWidth: 1100, alignment: .leading)
                        .padding(.vertical, 24)
                }
            #else
                List {
                    Section {
                        content
                    } footer: {
                        Text(verbatim: "تُحفظ المفاتيح على هذا الجهاز فقط ولا تغادره، وتُحفظ تلقائياً أثناء الإدخال. الحقل الفارغ لا يمسح مفتاحاً محفوظاً.")
                    }
                }
                .navigationTitle(Text(verbatim: "مفاتيح API"))
            #endif
        }
        .onDisappear {
            saveAll(showMessage: false)
        }
        .task {
            // Keys may have been saved after launch, when restore() at
            // startup still saw an unconfigured Trakt client.
            if !trakt.isConnected, trakt.isConfigured {
                await trakt.restore()
            }
        }
        .onChange(of: trakt.pendingCode?.userCode) { _, newCode in
            autoOpenActivationPage(for: newCode)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            #if os(tvOS)
                Text(verbatim: "مفاتيح API")
                    .font(.largeTitle.bold())
                Text(verbatim: "تُحفظ المفاتيح على هذا الجهاز فقط ولا تغادره، وتُحفظ تلقائياً أثناء الإدخال. الحقل الفارغ لا يمسح مفتاحاً محفوظاً.")
                    .foregroundStyle(.secondary)
            #endif

            ForEach(Self.primaryFields) { field in
                fieldRow(field)
            }

            // Advanced optional keys stay folded away by default so the
            // screen shows only what most people need. Saved values are
            // untouched — folding only hides the fields.
            Button {
                withAnimation { showAdvancedKeys.toggle() }
            } label: {
                HStack {
                    Text(verbatim: "مفاتيح متقدمة اختيارية")
                        .font(.headline)
                    Spacer()
                    Image(systemName: showAdvancedKeys ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
            }
            .jullRowButtonStyle()

            if showAdvancedKeys {
                ForEach(Self.advancedFields) { field in
                    fieldRow(field)
                }
            }

            if let pasteMessage {
                Label {
                    Text(verbatim: pasteMessage)
                } icon: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(.orange)
                }
                .font(.caption)
            }

            HStack(spacing: 16) {
                Button {
                    saveAll(showMessage: true)
                } label: {
                    Text(verbatim: "حفظ المفاتيح")
                }
                .jullProminentButtonStyle()

                Button(role: .destructive) {
                    clearAll()
                } label: {
                    Text(verbatim: "مسح الكل")
                }
                .jullRowButtonStyle()
            }

            if savedMessage {
                Label {
                    Text(verbatim: "تم الحفظ على هذا الجهاز.")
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
                .jullRowButtonStyle()
                .disabled(isTesting)
                statusRow(title: "TMDB", status: tmdbStatus)
                statusRow(title: "MDBList", status: mdblistStatus)
            }

            Divider()

            traktSection

            Divider()

            transferSection
        }
    }

    /// Phone -> Apple TV transfer of API keys and subscriptions, encrypted
    /// on the local network (see JULLTransfer.swift). No server involved.
    @ViewBuilder
    private var transferSection: some View {
        #if os(tvOS)
            JULLTransferReceiverView()
        #elseif os(iOS)
            JULLTransferSenderView(payload: transferPayload)
        #endif
    }

    private var transferPayload: JULLTransferPayload {
        var keys: [String: String] = [:]
        for field in Self.fields {
            let current = value(for: field).trimmingCharacters(in: .whitespacesAndNewlines)
            if !current.isEmpty { keys[field.infoKey] = current }
        }
        return JULLTransferPayload(
            apiKeys: keys,
            playlists: playlists.map {
                JULLTransferPayload.PlaylistData(
                    name: $0.name,
                    serverURL: $0.serverURL,
                    username: $0.username,
                    password: $0.password,
                    sourceTypeRaw: $0.sourceTypeRaw,
                    epgURL: $0.epgURL,
                    macAddress: $0.macAddress
                )
            },
            externalSources: ExternalAudioStore.sources
        )
    }

    // MARK: - Field rows

    private func fieldRow(_ field: APIKeyField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: field.title)
                    .font(.headline)
                Spacer(minLength: 8)
                savedBadge(for: field)
            }
            Text(verbatim: field.hint)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                keyInput(for: field)

                Button {
                    toggleReveal(field)
                } label: {
                    Image(systemName: revealedFields.contains(field.infoKey) ? "eye.slash" : "eye")
                }
                .jullRowButtonStyle()
                .accessibilityLabel(Text(verbatim: revealedFields.contains(field.infoKey) ? "إخفاء المفتاح" : "إظهار المفتاح"))

                #if os(iOS)
                    Button {
                        paste(into: field)
                    } label: {
                        Label {
                            Text(verbatim: "لصق")
                        } icon: {
                            Image(systemName: "doc.on.clipboard")
                        }
                        .font(.caption)
                    }
                    .jullRowButtonStyle()
                    .accessibilityLabel(Text(verbatim: "لصق من الحافظة"))
                #endif

                if !value(for: field).isEmpty {
                    Button(role: .destructive) {
                        clear(field)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .jullRowButtonStyle()
                    .accessibilityLabel(Text(verbatim: "مسح الحقل"))
                }
            }
        }
        .onChange(of: value(for: field)) { _, newValue in
            touchedFields.insert(field.infoKey)
            savedMessage = false
            scheduleAutosave(for: field, value: newValue)
        }
    }

    @ViewBuilder
    private func keyInput(for field: APIKeyField) -> some View {
        Group {
            if revealedFields.contains(field.infoKey) {
                TextField(field.title, text: binding(for: field))
            } else {
                SecureField(field.title, text: binding(for: field))
            }
        }
        .font(.body.monospaced())
        .jullKeyInputTraits()
        .onSubmit {
            saveField(infoKey: field.infoKey, rawValue: value(for: field))
        }
        #if os(tvOS)
            .textFieldStyle(.plain)
            .padding(14)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        #endif
    }

    /// Saved state without ever showing the key itself: fixed dots plus
    /// the character count, so the user can confirm what is stored.
    @ViewBuilder
    private func savedBadge(for field: APIKeyField) -> some View {
        let current = sanitized(value(for: field), for: field.infoKey)
        let saved = savedSnapshot[field.infoKey] ?? ""
        if !current.isEmpty, current == saved {
            Label {
                Text(verbatim: "محفوظ •••••••• (\(current.count) حرف)")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .font(.caption)
            .foregroundStyle(.green)
        } else if !current.isEmpty {
            Label {
                Text(verbatim: "يُحفظ تلقائياً…")
            } icon: {
                Image(systemName: "clock")
            }
            .font(.caption)
            .foregroundStyle(.orange)
        } else if !saved.isEmpty, touchedFields.contains(field.infoKey) {
            Label {
                Text(verbatim: "سيُحذف المحفوظ")
            } icon: {
                Image(systemName: "trash")
            }
            .font(.caption)
            .foregroundStyle(.orange)
        } else if !saved.isEmpty {
            Label {
                Text(verbatim: "محفوظ على الجهاز •••••••• (\(saved.count) حرف)")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .font(.caption)
            .foregroundStyle(.green)
        } else {
            Text(verbatim: "غير مُدخل")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Field value plumbing

    private func binding(for field: APIKeyField) -> Binding<String> {
        switch field.infoKey {
        case "TMDBAccessToken": $tmdbAccessToken
        case "MDBListAPIKey": $mdblistAPIKey
        case "TraktClientID": $traktClientID
        case "TraktClientSecret": $traktClientSecret
        case "SimklClientID": $simklClientID
        case "SimklClientSecret": $simklClientSecret
        case "MDBListClientID": $mdblistClientID
        case "OpenSubtitlesAPIKey": $openSubtitlesAPIKey
        default: .constant("")
        }
    }

    private func value(for field: APIKeyField) -> String {
        switch field.infoKey {
        case "TMDBAccessToken": tmdbAccessToken
        case "MDBListAPIKey": mdblistAPIKey
        case "TraktClientID": traktClientID
        case "TraktClientSecret": traktClientSecret
        case "SimklClientID": simklClientID
        case "SimklClientSecret": simklClientSecret
        case "MDBListClientID": mdblistClientID
        case "OpenSubtitlesAPIKey": openSubtitlesAPIKey
        default: ""
        }
    }

    private func setValue(_ newValue: String, for field: APIKeyField) {
        switch field.infoKey {
        case "TMDBAccessToken": tmdbAccessToken = newValue
        case "MDBListAPIKey": mdblistAPIKey = newValue
        case "TraktClientID": traktClientID = newValue
        case "TraktClientSecret": traktClientSecret = newValue
        case "SimklClientID": simklClientID = newValue
        case "SimklClientSecret": simklClientSecret = newValue
        case "MDBListClientID": mdblistClientID = newValue
        case "OpenSubtitlesAPIKey": openSubtitlesAPIKey = newValue
        default: break
        }
    }

    /// Trims paste artefacts: surrounding whitespace/quotes, and a
    /// "Bearer " prefix on the TMDB token.
    private func sanitized(_ raw: String, for infoKey: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2,
           (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'"))
        {
            value = String(value.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if infoKey == "TMDBAccessToken", value.lowercased().hasPrefix("bearer ") {
            value = String(value.dropFirst("bearer ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private func toggleReveal(_ field: APIKeyField) {
        if revealedFields.contains(field.infoKey) {
            revealedFields.remove(field.infoKey)
        } else {
            revealedFields.insert(field.infoKey)
        }
    }

    #if os(iOS)
        private func paste(into field: APIKeyField) {
            // UIPasteboard is iOS-only here (unavailable on tvOS).
            guard let pasted = UIPasteboard.general.string,
                  !sanitized(pasted, for: field.infoKey).isEmpty
            else {
                pasteMessage = "الحافظة فارغة — انسخ المفتاح أولاً ثم اضغط لصق."
                return
            }
            pasteMessage = nil
            setValue(pasted, for: field)
            // A paste is a deliberate, complete entry: persist it now,
            // not only after the autosave debounce.
            saveField(infoKey: field.infoKey, rawValue: pasted)
        }
    #endif

    private func clear(_ field: APIKeyField) {
        autosaveTasks[field.infoKey]?.cancel()
        setValue("", for: field)
        saveField(infoKey: field.infoKey, rawValue: "")
    }

    // MARK: - Saving

    private func scheduleAutosave(for field: APIKeyField, value: String) {
        autosaveTasks[field.infoKey]?.cancel()
        let infoKey = field.infoKey
        autosaveTasks[infoKey] = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            saveField(infoKey: infoKey, rawValue: value)
        }
    }

    private func saveField(infoKey: String, rawValue: String) {
        let clean = sanitized(rawValue, for: infoKey)
        JULLAPIKeys.save(clean, for: infoKey)
        savedSnapshot[infoKey] = clean
        touchedFields.remove(infoKey)
    }

    /// Writes every edited or non-empty field. An untouched empty field
    /// is skipped, so it can never delete a key saved earlier.
    private func saveAll(showMessage: Bool) {
        for task in autosaveTasks.values {
            task.cancel()
        }
        autosaveTasks.removeAll()
        for field in Self.fields {
            let raw = value(for: field)
            if touchedFields.contains(field.infoKey)
                || !sanitized(raw, for: field.infoKey).isEmpty
            {
                saveField(infoKey: field.infoKey, rawValue: raw)
            }
        }
        if showMessage {
            savedMessage = true
        }
    }

    private func clearAll() {
        for task in autosaveTasks.values {
            task.cancel()
        }
        autosaveTasks.removeAll()
        for field in Self.fields {
            JULLAPIKeys.save("", for: field.infoKey)
            savedSnapshot[field.infoKey] = ""
            setValue("", for: field)
        }
        touchedFields.removeAll()
        revealedFields.removeAll()
        savedMessage = false
        pasteMessage = nil
        tmdbStatus = .idle
        mdblistStatus = .idle
    }

    // MARK: - Connection test

    private var isTesting: Bool {
        tmdbStatus == .testing || mdblistStatus == .testing
    }

    /// The value to test: what is in the field right now, falling back
    /// to the saved/build value only when the field is empty.
    private func currentOrSaved(_ infoKey: String) -> String? {
        guard let field = Self.fields.first(where: { $0.infoKey == infoKey }) else {
            return JULLAPIKeys.resolved(for: infoKey)
        }
        let current = sanitized(value(for: field), for: infoKey)
        return current.isEmpty ? JULLAPIKeys.resolved(for: infoKey) : current
    }

    private func testKeys() async {
        // Persist the fields first, then test the very values on screen.
        saveAll(showMessage: false)
        let tmdbToken = currentOrSaved("TMDBAccessToken")
        let mdblistKey = currentOrSaved("MDBListAPIKey")
        tmdbStatus = .testing
        mdblistStatus = .testing
        async let tmdb = testTMDB(token: tmdbToken)
        async let mdblist = testMDBList(key: mdblistKey)
        tmdbStatus = await tmdb
        mdblistStatus = await mdblist
    }

    private func testTMDB(token: String?) async -> APIKeyTestStatus {
        guard let token, !token.isEmpty else {
            return .failure("لا يوجد مفتاح — الصقه في حقل TMDB بالأعلى")
        }
        guard let url = URL(string: "https://api.themoviedb.org/3/authentication") else {
            return .failure("رابط غير صالح")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return await perform(request)
    }

    private func testMDBList(key: String?) async -> APIKeyTestStatus {
        guard let key, !key.isEmpty else {
            return .failure("لا يوجد مفتاح — الصقه في حقل MDBList بالأعلى")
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

    // MARK: - Trakt official connect

    /// Trakt's current public-client flow needs only the Client ID:
    /// new Trakt apps receive no Client Secret. The secret field stays
    /// for older apps that have one, but it never gates connecting.
    /// TraktClient reads values dynamically through JULLAPIKeys.resolved,
    /// so saving here takes effect immediately.
    private var hasTraktCredentials: Bool {
        !sanitized(traktClientID, for: "TraktClientID").isEmpty || trakt.isConfigured
    }

    private var traktSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "ربط Trakt الرسمي")
                .font(.title3.bold())

            if trakt.isConnected {
                traktConnected
            } else if let code = trakt.pendingCode {
                traktPending(code)
            } else if hasTraktCredentials {
                traktReady
            } else {
                traktSetup
            }

            if let traktMessage {
                Text(verbatim: traktMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let error = trakt.connectionError, !trakt.isConnected {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private var traktConnected: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(verbatim: "مرتبط بحساب Trakt")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if let username = trakt.username {
                Text(verbatim: "@\(username)")
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Text(verbatim: "تُزامَن مشاهداتك مع Trakt تلقائياً، وتظهر خيارات الاستيراد في «الخدمات المرتبطة».")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                Task { await trakt.disconnect() }
            } label: {
                Text(verbatim: "قطع ارتباط Trakt")
            }
            .jullRowButtonStyle()
        }
    }

    private func traktPending(_ code: TraktDeviceCode) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "وافق على الربط من متصفحك، ثم ارجع إلى التطبيق:")
                .foregroundStyle(.secondary)

            Text(verbatim: code.userCode)
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .tracking(4)
                .environment(\.layoutDirection, .leftToRight)

            Text(verbatim: "auth.trakt.tv/activate/\(code.userCode)")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .environment(\.layoutDirection, .leftToRight)

            HStack(spacing: 10) {
                ProgressView()
                Text(verbatim: "بانتظار موافقتك…")
                    .foregroundStyle(.secondary)
            }

            #if os(tvOS)
                if let url = TraktClient.activationURL(for: code.userCode) {
                    VStack(alignment: .leading, spacing: 8) {
                        QRCodeView(string: url.absoluteString)
                            .frame(width: 200, height: 200)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        Text(verbatim: "امسح الرمز بجوالك للموافقة")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            #else
                if let url = TraktClient.activationURL(for: code.userCode) {
                    Button {
                        openURL(url)
                    } label: {
                        Label {
                            Text(verbatim: "فتح رابط التفعيل")
                        } icon: {
                            Image(systemName: "safari")
                        }
                    }
                    .jullProminentButtonStyle()
                }
            #endif

            Button(role: .cancel) {
                trakt.cancelConnect()
            } label: {
                Text(verbatim: "إلغاء الربط")
            }
            .jullRowButtonStyle()
        }
    }

    private var traktReady: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "غير مربوط")
                .foregroundStyle(.secondary)

            Button {
                connectTrakt()
            } label: {
                Label {
                    Text(verbatim: "ربط Trakt رسمياً")
                } icon: {
                    Image(systemName: "link")
                }
            }
            .jullProminentButtonStyle()
            .disabled(trakt.isConnecting)

            if trakt.isConnecting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(verbatim: "جاري طلب رمز الربط من Trakt…")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var traktSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "غير مربوط")
                .foregroundStyle(.secondary)
            Text(verbatim: "الربط الذكي يحتاج معرف تطبيق JULL مرة واحدة: أضفه في GitHub كسرّ TRAKT_CLIENT_ID فيُضمَّن في البناءات القادمة ويعمل الربط بضغطة، أو الصقه يدوياً في «مفاتيح متقدمة اختيارية» بالأعلى.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #if os(tvOS)
                Text(verbatim: "trakt.tv/oauth/applications")
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
            #else
                Button {
                    if let url = URL(string: "https://trakt.tv/oauth/applications") {
                        openURL(url)
                    }
                } label: {
                    Label {
                        Text(verbatim: "فتح موقع Trakt")
                    } icon: {
                        Image(systemName: "safari")
                    }
                }
                .jullProminentButtonStyle()
            #endif
        }
    }

    private func connectTrakt() {
        traktMessage = nil
        // Persist the fields first: TraktClient resolves its credentials
        // from storage at request time.
        saveAll(showMessage: false)
        guard trakt.isConfigured else {
            traktMessage = "لا معرف تطبيق بعد: أضف TRAKT_CLIENT_ID في GitHub مرة واحدة، أو الصقه في المفاتيح المتقدمة."
            return
        }
        trakt.connect()
    }

    /// Opens the activation page as soon as Trakt issues a code, once
    /// per code, so returning to the app never reopens the browser.
    /// tvOS has no browser: the code, URL and QR code are shown instead.
    private func autoOpenActivationPage(for userCode: String?) {
        #if !os(tvOS)
            guard let userCode, autoOpenedTraktCode != userCode,
                  let url = TraktClient.activationURL(for: userCode)
            else { return }
            autoOpenedTraktCode = userCode
            openURL(url)
        #endif
    }
}

// MARK: - Platform helpers

private extension View {
    /// Individually tappable/focusable buttons inside a List row or a
    /// tvOS settings column.
    @ViewBuilder
    func jullRowButtonStyle() -> some View {
        #if os(tvOS)
            buttonStyle(.bordered)
        #else
            buttonStyle(.borderless)
        #endif
    }

    /// Prominent buttons sit on the neutral (white in dark mode) accent,
    /// so their label must be dark or it disappears into the background.
    func jullProminentButtonStyle() -> some View {
        buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(.black)
    }

    /// Keys are machine text: no autocapitalization, no autocorrection.
    /// textInputAutocapitalization does not exist on macOS.
    @ViewBuilder
    func jullKeyInputTraits() -> some View {
        #if os(macOS)
            autocorrectionDisabled()
        #else
            textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #endif
    }
}
