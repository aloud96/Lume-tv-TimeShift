//
//  JULLPersonView.swift
//  JULL
//
//  Actor page: tapping a cast member shows their works from the user's own
//  library first (movies + series, deduped across copies), with a short
//  TMDB biography when available. Nothing is invented — a title appears
//  only if a CastMember row links this person to a library title, and the
//  biography comes from TMDB or stays absent.
//

import SwiftData
import SwiftUI

/// Navigation value for the actor page, built from a cast row.
struct JULLPersonRef: Hashable {
    let tmdbPersonId: Int
    let name: String
    let profilePath: String?

    init(_ member: CastMember) {
        tmdbPersonId = member.tmdbPersonId
        name = member.name
        profilePath = member.profilePath
    }
}

private struct JULLPersonBio: Decodable {
    let biography: String?
    let birthday: String?
    let placeOfBirth: String?
    let profilePath: String?

    enum CodingKeys: String, CodingKey {
        case biography
        case birthday
        case placeOfBirth = "place_of_birth"
        case profilePath = "profile_path"
    }
}

struct JULLPersonView: View {
    let person: JULLPersonRef

    @Query private var castRows: [CastMember]
    @Environment(\.modelContext) private var modelContext
    @State private var extraMovies: [Movie] = []
    @State private var extraSeries: [Series] = []
    @State private var bio: JULLPersonBio?
    @State private var sort: JULLPersonSort = .newest

    init(person: JULLPersonRef) {
        self.person = person
        let id = person.tmdbPersonId
        _castRows = Query(filter: #Predicate<CastMember> { $0.tmdbPersonId == id })
    }

    private enum JULLPersonSort: String, CaseIterable {
        case newest = "الأحدث"
        case rating = "الأعلى تقييماً"
        case name = "الاسم"
    }

    // MARK: Library works (deduped across copies of the same title)

    private var movies: [Movie] {
        var best: [String: Movie] = [:]
        for movie in castRows.compactMap(\.movie) + extraMovies {
            let key = movie.tmdbId.map { "tmdb-\($0)" } ?? movie.titleGroupKey ?? movie.id
            if let existing = best[key] {
                if copyScore(movie) > copyScore(existing) { best[key] = movie }
            } else {
                best[key] = movie
            }
        }
        return sorted(Array(best.values),
                      date: { $0.releaseDate }, rating: { $0.rating }, name: { $0.name })
    }

    private var seriesList: [Series] {
        var best: [String: Series] = [:]
        for series in castRows.compactMap(\.series) + extraSeries {
            let key = series.tmdbId.map { "tmdb-\($0)" } ?? series.titleGroupKey ?? series.id
            if let existing = best[key] {
                if series.isCategoryGroupPrimary, !existing.isCategoryGroupPrimary {
                    best[key] = series
                }
            } else {
                best[key] = series
            }
        }
        return sorted(Array(best.values),
                      date: { $0.releaseDate },
                      rating: { Double($0.rating ?? "") ?? 0 },
                      name: { $0.name })
    }

    private func copyScore(_ movie: Movie) -> Int {
        (movie.isCategoryGroupPrimary ? 4 : 0)
            + (movie.isWatched ? 2 : 0)
            + (movie.watchProgress > 0 ? 1 : 0)
    }

    private func sorted<T>(_ items: [T],
                           date: (T) -> String?,
                           rating: (T) -> Double,
                           name: (T) -> String) -> [T] {
        switch sort {
        case .newest:
            return items.sorted { (date($0) ?? "") > (date($1) ?? "") }
        case .rating:
            return items.sorted { rating($0) > rating($1) }
        case .name:
            return items.sorted { name($0) < name($1) }
        }
    }

    // MARK: Body

    var body: some View {
        // Compute each deduped list once per render: the computed
        // properties rebuild and re-sort on every access, and this body
        // (plus the header count) used to access them many times, which
        // can hang the main thread for a prolific actor.
        let movies = self.movies
        let seriesList = self.seriesList
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header(count: movies.count + seriesList.count)
                sortBar
                if movies.isEmpty && seriesList.isEmpty {
                    Text("لا أعمال لهذا الممثل في مكتبتك بعد. تظهر الأعمال هنا متى ارتبطت بيانات الطاقم بعناوين اشتراكك.")
                        .foregroundStyle(.secondary)
                }
                if !movies.isEmpty {
                    sectionTitle("أفلام", count: movies.count)
                    grid {
                        ForEach(movies, id: \.persistentModelID) { movie in
                            NavigationLink(value: movie) {
                                MovieCardView(movie: movie, fillsWidth: true)
                                    .overlay(alignment: .topTrailing) {
                                        ratingPill(movie.rating)
                                    }
                                    .overlay(alignment: .bottom) {
                                        progressBar(movie)
                                    }
                            }
                            .posterCardButtonStyle()
                        }
                    }
                }
                if !seriesList.isEmpty {
                    sectionTitle("مسلسلات", count: seriesList.count)
                    grid {
                        ForEach(seriesList, id: \.persistentModelID) { series in
                            NavigationLink(value: series) {
                                SeriesCardView(series: series, fillsWidth: true)
                                    .overlay(alignment: .topTrailing) {
                                        ratingPill(Double(series.rating ?? "") ?? 0)
                                    }
                            }
                            .posterCardButtonStyle()
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .navigationTitle(person.name)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
        .navigationDestination(for: Series.self) { SeriesDetailView(series: $0) }
        .task(id: person.tmdbPersonId) { await loadBio(); await loadAllWorks() }
    }

    private func header(count: Int) -> some View {
        HStack(alignment: .top, spacing: 24) {
            CachedAsyncImage(
                url: TMDBClient.profileURL(bio?.profilePath ?? person.profilePath, size: "w342"),
                maxPixelSize: 220
            ) { phase in
                switch phase {
                case let .success(image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle().fill(Color.gray.opacity(0.25))
                        .overlay {
                            Image(systemName: "person.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 140, height: 140)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 8) {
                Text(person.name)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)
                if let meta = bioMeta {
                    Text(meta)
                        .foregroundStyle(.secondary)
                }
                Text("\(count) عنواناً في مكتبتك")
                    .font(.headline)
                if let biography = bio?.biography, !biography.isEmpty {
                    Text(biography)
                        .lineLimit(6)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var bioMeta: String? {
        let parts = [bio?.birthday, bio?.placeOfBirth]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var sortBar: some View {
        HStack(spacing: 12) {
            Text("فرز:")
                .foregroundStyle(.secondary)
            ForEach(JULLPersonSort.allCases, id: \.self) { option in
                Button(option.rawValue) { sort = option }
                    .buttonStyle(.bordered)
                    .tint(sort == option ? .primary : .secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.title2.weight(.bold))
            Text("\(count)").foregroundStyle(.secondary)
        }
    }

    private func grid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: PosterCardMetrics.gridMinimum), spacing: PosterCardMetrics.gridSpacing)],
            alignment: .leading,
            spacing: PosterCardMetrics.gridSpacing
        ) {
            content()
        }
    }

    @ViewBuilder
    private func ratingPill(_ rating: Double) -> some View {
        if rating > 0 {
            Label(String(format: "%.1f", min(rating, 10)), systemImage: "star.fill")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.65), in: Capsule())
                .foregroundStyle(.white)
                .padding(8)
        }
    }

    @ViewBuilder
    private func progressBar(_ movie: Movie) -> some View {
        if let duration = movie.durationSecs, duration > 0,
           movie.watchProgress > 0, !movie.isWatched {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.3))
                    Rectangle().fill(.white)
                        .frame(width: geo.size.width * min(movie.watchProgress / Double(duration), 1))
                }
            }
            .frame(height: 4)
            .padding(.horizontal, 8)
            .padding(.bottom, 64)
        }
    }

    // MARK: All works in the library (name search + TMDB credits match)

    private struct JULLCredits: Decodable {
        struct Item: Decodable { let id: Int; let mediaType: String?
            enum CodingKeys: String, CodingKey { case id; case mediaType = "media_type" } }
        let cast: [Item]
    }

    private func loadAllWorks() async {
        let name = person.name
        // TMDB combined credits matched by TMDB id (Arabic names preferred).
        var movieIds: [Int] = []
        var tvIds: [Int] = []
        if person.tmdbPersonId > 0,
           let token = JULLAPIKeys.resolved(for: "TMDBAccessToken"),
           let url = URL(string: "https://api.themoviedb.org/3/person/\(person.tmdbPersonId)/combined_credits?language=ar-SA") {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let credits = try? JSONDecoder().decode(JULLCredits.self, from: data) {
                movieIds = credits.cast.filter { $0.mediaType == "movie" }.map(\.id)
                tvIds = credits.cast.filter { $0.mediaType == "tv" }.map(\.id)
            }
        }
        // The library is huge and one title can have thousands of copies.
        // Scanning and realising every matching copy on the main context
        // (the old code) hung and killed the app on actor tap, so the scan
        // runs on a background context, reads only the dedupe fields, and
        // returns one identifier per distinct title to hydrate here.
        let container = modelContext.container
        let found = await Task.detached(priority: .userInitiated) {
            JULLPersonWorksFetcher.fetch(container: container, name: name,
                                         movieIds: movieIds, tvIds: tvIds)
        }.value
        extraMovies = hydrate(found.movies, as: Movie.self)
        extraSeries = hydrate(found.series, as: Series.self)
    }

    private func hydrate<Model: PersistentModel>(_ ids: [PersistentIdentifier],
                                                 as type: Model.Type) -> [Model] {
        var rows: [Model] = []
        for chunkStart in stride(from: 0, to: ids.count, by: 400) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + 400, ids.count)])
            let descriptor = FetchDescriptor<Model>(
                predicate: #Predicate { chunk.contains($0.persistentModelID) })
            rows += (try? modelContext.fetch(descriptor)) ?? []
        }
        return rows
    }

    // MARK: TMDB biography (real data only; absent stays absent)

    private func loadBio() async {
        guard person.tmdbPersonId > 0,
              let token = JULLAPIKeys.resolved(for: "TMDBAccessToken") else { return }
        // Arabic first; many biographies exist only in English on TMDB.
        for language in ["ar-SA", "en-US"] {
            guard let url = URL(string: "https://api.themoviedb.org/3/person/\(person.tmdbPersonId)?language=\(language)")
            else { continue }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "accept")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(JULLPersonBio.self, from: data)
            else { continue }
            bio = decoded
            if let biography = decoded.biography, !biography.isEmpty { return }
        }
    }
}

/// Background scan for an actor's library works. Returns one identifier per
/// distinct title (best copy), never managed objects across contexts.
/// Predicate shapes mirror the proven ones in SearchFetching/GenrePageFetcher
/// and TitleGroupStateLookup: optional-contains with `?? false`, and an
/// optional-element array `contains` for TMDB ids, chunked under SQLite's
/// bound-parameter cap.
nonisolated enum JULLPersonWorksFetcher {
    struct Found: Sendable {
        var movies: [PersistentIdentifier] = []
        var series: [PersistentIdentifier] = []
    }

    /// Copies scanned per query; distinct titles are what the page shows,
    /// and a title's copies beyond this only repeat a title already found.
    private static let scanLimit = 20_000

    static func fetch(container: ModelContainer, name: String,
                      movieIds: [Int], tvIds: [Int]) -> Found {
        let context = ModelContext(container)
        var found = Found()
        var movieBest: [String: (id: PersistentIdentifier, score: Int)] = [:]
        var seriesBest: [String: (id: PersistentIdentifier, primary: Bool)] = [:]

        func consider(movie: Movie) {
            let key = movie.tmdbId.map { "tmdb-\($0)" } ?? movie.titleGroupKey ?? movie.id
            let score = (movie.isCategoryGroupPrimary ? 4 : 0)
                + (movie.isWatched ? 2 : 0)
                + (movie.watchProgress > 0 ? 1 : 0)
            if let existing = movieBest[key], existing.score >= score { return }
            movieBest[key] = (movie.persistentModelID, score)
        }
        func consider(series: Series) {
            let key = series.tmdbId.map { "tmdb-\($0)" } ?? series.titleGroupKey ?? series.id
            if let existing = seriesBest[key], existing.primary || !series.isCategoryGroupPrimary {
                return
            }
            seriesBest[key] = (series.persistentModelID, series.isCategoryGroupPrimary)
        }

        // 1) Provider cast strings already in the library.
        var movieName = FetchDescriptor<Movie>(
            predicate: #Predicate { ($0.actors?.localizedStandardContains(name) ?? false) })
        movieName.fetchLimit = scanLimit
        movieName.propertiesToFetch = [\Movie.id, \Movie.tmdbId, \Movie.titleGroupKey,
                                       \Movie.isCategoryGroupPrimary, \Movie.isWatched,
                                       \Movie.watchProgress]
        for movie in (try? context.fetch(movieName)) ?? [] { consider(movie: movie) }

        var seriesName = FetchDescriptor<Series>(
            predicate: #Predicate { ($0.cast?.localizedStandardContains(name) ?? false) })
        seriesName.fetchLimit = scanLimit
        seriesName.propertiesToFetch = [\Series.id, \Series.tmdbId, \Series.titleGroupKey,
                                        \Series.isCategoryGroupPrimary]
        for series in (try? context.fetch(seriesName)) ?? [] { consider(series: series) }

        // 2) TMDB combined credits matched by TMDB id, chunked.
        for chunkStart in stride(from: 0, to: movieIds.count, by: 400) {
            let chunk: [Int?] = movieIds[chunkStart..<min(chunkStart + 400, movieIds.count)]
                .map { Optional($0) }
            var descriptor = FetchDescriptor<Movie>(
                predicate: #Predicate { chunk.contains($0.tmdbId) })
            descriptor.fetchLimit = scanLimit
            descriptor.propertiesToFetch = movieName.propertiesToFetch
            for movie in (try? context.fetch(descriptor)) ?? [] { consider(movie: movie) }
        }
        for chunkStart in stride(from: 0, to: tvIds.count, by: 400) {
            let chunk: [Int?] = tvIds[chunkStart..<min(chunkStart + 400, tvIds.count)]
                .map { Optional($0) }
            var descriptor = FetchDescriptor<Series>(
                predicate: #Predicate { chunk.contains($0.tmdbId) })
            descriptor.fetchLimit = scanLimit
            descriptor.propertiesToFetch = seriesName.propertiesToFetch
            for series in (try? context.fetch(descriptor)) ?? [] { consider(series: series) }
        }

        found.movies = movieBest.values.map(\.id)
        found.series = seriesBest.values.map(\.id)
        return found
    }
}
