//
//  JULLRatingBadges.swift
//  JULL
//
//  Compact brand badges for the aggregator-rating pills on the movie /
//  series detail screens (iOS + tvOS), drawn natively in SwiftUI — no
//  network images, no blur, no shadows, so the tvOS row stays light.
//  Also owns the score typography (bold primary number, smaller gray
//  denominator) and the hero-rating rule: the top ★ value always matches
//  the primary displayed source (IMDb first, TMDB fallback).
//

import SwiftUI
import SwiftData

// MARK: - Score parsing & hero consistency

extension ExternalRating {
    /// The numeric score exactly as branded (7.6 for IMDb, 85 for RT,
    /// 67 for Metacritic, 4.1 for Letterboxd), or nil if unparsable.
    var jullNumericScore: Double? {
        let head = value.split(separator: "/").first.map(String.init) ?? value
        return Double(head.replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespaces))
    }

    /// Score split for typography: the primary number plus the smaller
    /// denominator suffix (`/10`, `/5`, `/100`, `%`), if any.
    var jullScoreParts: (primary: String, suffix: String?) {
        if let slash = value.firstIndex(of: "/") {
            return (String(value[value.startIndex ..< slash]),
                    String(value[slash...]))
        }
        if value.hasSuffix("%") {
            return (String(value.dropLast()), "%")
        }
        return (value, nil)
    }

    /// The hero ★ rating on a 0…10 scale, taken from the primary displayed
    /// source so the hero never conflicts with the pills below it: IMDb
    /// when present, otherwise TMDB (percent ÷ 10). Nil when neither is
    /// available — callers then keep their existing provider/TMDB value.
    static func jullHeroRating10(from ratings: [ExternalRating]) -> Double? {
        if let imdb = ratings.first(where: { $0.source == .imdb }),
           let score = imdb.jullNumericScore, score > 0 {
            return min(score, 10)
        }
        if let tmdb = ratings.first(where: { $0.source == .tmdb }),
           let score = tmdb.jullNumericScore, score > 0 {
            return min(score / 10, 10)
        }
        return nil
    }

    /// Ratings to display on a detail screen. MDBList pills when they
    /// exist; otherwise a single honest TMDB pill built from the local
    /// TMDB vote average already shown in the hero (0…10), so the row
    /// never silently vanishes. Empty only when neither exists — the
    /// view then shows an honest unavailable note. No invented numbers.
    /// Vote count under the score, Chillio-style (`354.7K votes`), only
    /// when MDBList actually supplied one — never invented.
    var jullVotesLabel: String? {
        guard let votes, votes > 0 else { return nil }
        let formatted: String
        switch votes {
        case 1_000_000...:
            formatted = String(format: "%.1fM", Double(votes) / 1_000_000)
        case 1_000...:
            formatted = String(format: "%.1fK", Double(votes) / 1_000)
        default:
            formatted = "\(votes)"
        }
        return "\(formatted) صوت"
    }

    static func jullDisplayRatings(external: [ExternalRating], localTMDB10: Double?) -> [ExternalRating] {
        if !external.isEmpty { return external }
        guard let localTMDB10, localTMDB10 > 0 else { return [] }
        return [ExternalRating(source: .tmdb,
                               value: String(format: "%.1f/10", min(localTMDB10, 10)))]
    }
}

// MARK: - Score typography

/// Bold bright primary score with a smaller secondary-gray denominator.
/// Forced LTR so `7.6/10` never reorders inside the Arabic RTL layout.
struct JULLRatingScoreText: View {
    let rating: ExternalRating
    var primarySize: CGFloat = 17
    var primaryColor: Color = .primary

    var body: some View {
        let parts = rating.jullScoreParts
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(parts.primary)
                .font(.system(size: primarySize, weight: .bold))
                .foregroundStyle(primaryColor)
            if let suffix = parts.suffix {
                Text(suffix)
                    .font(.system(size: primarySize * 0.72, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - Brand badge

/// A compact aggregator brand mark drawn with shapes and text only.
/// `scale` 1 ≈ iOS pill height; tvOS passes a larger scale for the
/// 10-foot UI. Every badge shares one height so pills align cleanly.
struct JULLRatingBrandBadge: View {
    let rating: ExternalRating
    var scale: CGFloat = 1

    private var height: CGFloat { 22 * scale }

    var body: some View {
        Group {
            switch rating.source {
            case .imdb: imdbBadge
            case .rottenTomatoes: tomatoBadge
            case .rtAudience: popcornBadge
            case .tmdb: tmdbBadge
            case .letterboxd: letterboxdBadge
            case .trakt: traktBadge
            case .metacritic: metacriticBadge
            }
        }
        .frame(height: height)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    // IMDb: rounded yellow rectangle, bold black wordmark.
    private var imdbBadge: some View {
        Text("IMDb")
            .font(.system(size: 11 * scale, weight: .heavy))
            .foregroundStyle(.black)
            .padding(.horizontal, 5 * scale)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 4 * scale, style: .continuous)
                    .fill(Color(red: 0.961, green: 0.773, blue: 0.086)) // #F5C518
            )
            .fixedSize()
    }

    // Rotten Tomatoes: red tomato when fresh (≥60%), green when rotten.
    private var isFresh: Bool { (rating.jullNumericScore ?? 0) >= 60 }

    private var tomatoBadge: some View {
        ZStack {
            Circle()
                .fill(isFresh
                    ? Color(red: 0.98, green: 0.22, blue: 0.16)
                    : Color(red: 0.35, green: 0.62, blue: 0.30))
                .frame(width: height * 0.92, height: height * 0.92)
                .offset(y: height * 0.06)
            // Leaf / stem on top.
            Ellipse()
                .fill(Color(red: 0.16, green: 0.55, blue: 0.25))
                .frame(width: height * 0.52, height: height * 0.22)
                .rotationEffect(.degrees(-14))
                .offset(y: -height * 0.40)
            // Highlight so it reads as a tomato, not a plain dot.
            Circle()
                .fill(.white.opacity(0.35))
                .frame(width: height * 0.22, height: height * 0.22)
                .offset(x: -height * 0.20, y: -height * 0.12)
        }
        .frame(width: height, height: height)
    }

    // RT Audience: popcorn bucket — yellow puffs over a red/white bucket.
    // Tipped (gray puffs) below 60%, mirroring the upright/tipped rule.
    private var popcornBadge: some View {
        ZStack {
            // Bucket: trapezoid with red stripes.
            BucketShape()
                .fill(.white)
                .frame(width: height * 0.78, height: height * 0.62)
                .overlay {
                    HStack(spacing: height * 0.10) {
                        ForEach(0 ..< 3, id: \.self) { _ in
                            Rectangle()
                                .fill(Color(red: 0.90, green: 0.16, blue: 0.20))
                                .frame(width: height * 0.11)
                        }
                    }
                    .clipShape(BucketShape())
                }
                .offset(y: height * 0.19)
            // Popcorn puffs.
            HStack(spacing: -height * 0.10) {
                ForEach(0 ..< 3, id: \.self) { index in
                    Circle()
                        .fill(isFresh
                            ? Color(red: 1.0, green: 0.85, blue: 0.35)
                            : Color(red: 0.72, green: 0.72, blue: 0.75))
                        .frame(width: height * 0.34, height: height * 0.34)
                        .offset(y: index == 1 ? -height * 0.10 : 0)
                }
            }
            .offset(y: -height * 0.26)
        }
        .frame(width: height, height: height)
    }

    // TMDB: teal-to-blue gradient badge with a clean wordmark.
    private var tmdbBadge: some View {
        Text("TMDB")
            .font(.system(size: 10 * scale, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 5 * scale)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 4 * scale, style: .continuous)
                    .fill(LinearGradient(
                        colors: [
                            Color(red: 0.05, green: 0.85, blue: 0.65),
                            Color(red: 0.01, green: 0.55, blue: 0.89)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
            )
            .fixedSize()
    }

    // Letterboxd: the three overlapping circles on a dark tile.
    private var letterboxdBadge: some View {
        HStack(spacing: -height * 0.20) {
            Circle().fill(Color(red: 1.0, green: 0.50, blue: 0.0)) // orange
                .frame(width: height * 0.52, height: height * 0.52)
            Circle().fill(Color(red: 0.0, green: 0.88, blue: 0.33)) // green
                .frame(width: height * 0.52, height: height * 0.52)
            Circle().fill(Color(red: 0.25, green: 0.74, blue: 0.96)) // blue
                .frame(width: height * 0.52, height: height * 0.52)
        }
        .padding(.horizontal, 5 * scale)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 4 * scale, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.13))
        )
        .fixedSize()
    }

    // Trakt: red rounded square with a bold white T.
    private var traktBadge: some View {
        Text("T")
            .font(.system(size: 13 * scale, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: height, height: height)
            .background(
                RoundedRectangle(cornerRadius: 5 * scale, style: .continuous)
                    .fill(Color(red: 0.93, green: 0.11, blue: 0.14))
            )
    }

    // Metacritic: square whose color follows the score, bold M.
    private var metacriticBadge: some View {
        let score = rating.jullNumericScore ?? 0
        let fill: Color = switch score {
        case 61...: Color(red: 0.0, green: 0.80, blue: 0.35) // green
        case 40 ..< 61: Color(red: 1.0, green: 0.80, blue: 0.0) // yellow
        default: Color(red: 1.0, green: 0.23, blue: 0.19) // red
        }
        return Text("M")
            .font(.system(size: 13 * scale, weight: .heavy))
            .foregroundStyle(score >= 40 && score < 61 ? .black : .white)
            .frame(width: height, height: height)
            .background(
                RoundedRectangle(cornerRadius: 4 * scale, style: .continuous)
                    .fill(fill)
            )
    }
}

/// Trapezoid popcorn bucket, wider at the top.
private struct BucketShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.14, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.14, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Home hero ratings (compact, 3–4 pills only)

extension ExternalRating {
    /// The hero subset: IMDb, TMDB, Rotten Tomatoes and its audience —
    /// never all seven, so the home hero stays uncluttered. Falls back to
    /// the honest local TMDB pill when no external ratings are stored.
    static func jullHeroRatings(external: [ExternalRating], localTMDB10: Double?) -> [ExternalRating] {
        let wanted: [Source] = [.imdb, .tmdb, .rottenTomatoes, .rtAudience]
        let picked = wanted.compactMap { source in external.first { $0.source == source } }
        if !picked.isEmpty { return picked }
        return jullDisplayRatings(external: [], localTMDB10: localTMDB10)
    }
}

/// Compact rating pills for the home hero, under the overview and above
/// the Details button. Same native badges as the detail screens, on a
/// calm dark capsule — no blur, no shadows, light on tvOS.
struct JULLHeroRatingsRow: View {
    let ratings: [ExternalRating]
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 10 * scale) {
            ForEach(ratings) { rating in
                HStack(spacing: 7 * scale) {
                    JULLRatingBrandBadge(rating: rating, scale: scale)
                    JULLRatingScoreText(rating: rating,
                                        primarySize: 16 * scale,
                                        primaryColor: .white)
                }
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
                .background(.black.opacity(0.45), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Series watched toggle (cross-file)
//
// SeriesDetailView.toggleWatched(_:) lives in a private extension, so the
// iOS play-arrangement button in SeriesDetailView+Sources.swift cannot see
// it. This internal, disfavoured overload replicates it for other files;
// inside SeriesDetailView.swift the original fileprivate one still wins.

extension SeriesDetailView {
    // Distinct signature (defaulted second parameter) so this is an
    // overload, not a redeclaration of the fileprivate original, while
    // cross-file callers can still write toggleWatched(episode).
    func toggleWatched(_ episode: Episode, jullCrossFile: Void = ()) {
        episode.setWatched(!episode.isWatched)
        WatchedTrackers.sync(episode: episode, watched: episode.isWatched)
        try? modelContext.save()
    }
}
