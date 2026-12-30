import Foundation

// library order

/// how the library is ordered. dates run newest first, ratings highest first, and titles a to z, until reversed.
public enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    /// the mac's order for each status, such as soonest first for waiting
    case automatic = "Automatic"
    case title = "Title", watched = "Date Watched", added = "Date Added", released = "Release Date", rating = "Your Rating"
    public var id: String { rawValue }

    /// sorts by title, or by key with ties in title order. items without a key come last in both directions,
    /// so reversing by date watched does not open on everything you have not watched.
    public static func sorted<T, K: Comparable>(_ items: [T], reversed: Bool, name: (T) -> String, key: ((T) -> K?)?) -> [T] {
        func byName(_ a: T, _ b: T) -> Bool { name(a).localizedStandardCompare(name(b)) == .orderedAscending }
        guard let key else { return items.sorted { reversed ? byName($1, $0) : byName($0, $1) } }
        return items.map { ($0, key($0)) }.sorted { a, b in
            switch (a.1, b.1) {
            case (let x?, let y?): return x == y ? byName(a.0, b.0) : (reversed ? x < y : x > y)
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return byName(a.0, b.0)
            }
        }.map(\.0)
    }
}

// library search

public enum LibrarySearch {
    /// true when the text contains the query, whether a subtitle is set off with a colon, as on tmdb, or a dash,
    /// as in note names, which cannot hold a colon
    public static func matches(_ query: String, _ text: String) -> Bool {
        if text.localizedCaseInsensitiveContains(query) { return true }
        let q = plain(query)
        return !q.isEmpty && plain(text).localizedCaseInsensitiveContains(q)
    }

    private static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").joined(separator: " ")
    }
}

// library summaries

/// display details for a title that is not on the watchlist, from cached tmdb details
public struct TitleSummary: Sendable, Hashable {
    public var name: String
    public var posterPath: String?
    public var year: Int?
    public var overview: String?
    public var genres: [String]
    public var status: String?

    public var posterURL: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w185\($0)") } }
}

extension Database {
    /// a movie's or show's name from details already fetched from tmdb, however old; nil when there are none
    public func cachedName(_ type: MediaType, _ tmdbId: Int) throws -> String? {
        let base = "\(type.rawValue)/\(tmdbId)"
        let keys = type == .movie
            ? [["append_to_response": "release_dates", "language": "en-US"], ["language": "en-US"]] : [["language": "en-US"]]
        for query in keys {
            guard let body = try cacheGet(TMDBClient.cacheKey(path: base, query: query))?.body,
                  let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
                  let name = json[type == .movie ? "title" : "name"] as? String, !name.isEmpty else { continue }
            return name
        }
        return nil
    }
}

extension WatchlistService {
    /// name, poster, year, overview, and genres for any movie or show, cached for 30 days
    public func summary(_ type: MediaType, _ tmdbId: Int) async throws -> TitleSummary {
        guard let client else { throw TMDBError.missingAPIKey }
        switch type {
        case .movie:
            let m = try await client.movie(tmdbId, ttl: CacheTTL.providers)
            return TitleSummary(name: m.title, posterPath: m.posterPath, year: DateText.normalize(m.releaseDate).flatMap { Int($0.prefix(4)) },
                                overview: m.overview, genres: (m.genres ?? []).map(\.name), status: m.status)
        case .tv:
            let s = try await client.tv(tmdbId, ttl: CacheTTL.providers)
            return TitleSummary(name: s.name, posterPath: s.posterPath, year: DateText.normalize(s.firstAirDate).flatMap { Int($0.prefix(4)) },
                                overview: s.overview, genres: [], status: s.status)
        }
    }

    /// adds a title you have reviewed back to the watchlist, keeping what the reviews say you watched
    @discardableResult
    public func addFromHistory(_ type: MediaType, _ tmdbId: Int) async throws -> Title {
        var t = try await add(SearchResult(id: tmdbId, mediaType: type.rawValue))
        let reviewed = try db.allReviews().filter { $0.tmdbId == tmdbId && $0.mediaType == type && $0.isSent }
        switch type {
        case .movie:
            try markReviewedMoviesWatched()
        case .tv:
            // watched through the last reviewed season, dated like that review
            if let last = reviewed.max(by: { $0.season < $1.season }) {
                let seasons = try db.seasons(tmdbId: tmdbId)
                if let count = seasons.first(where: { $0.seasonNumber == last.season })?.episodeCount, count > 0 {
                    let eps = EpisodeMath.upTo(EpisodeRef(season: last.season, episode: count), seasons: seasons)
                    try db.setWatched(tmdbId: tmdbId, eps, watched: true, on: last.finishedOn ?? today)
                }
            }
        }
        t = try resolve(tmdbId, type)
        return t
    }
}
