import Foundation

// release calendar

/// one thing landing on a day: a tv episode, or a movie release
public struct CalendarEvent: Identifiable, Hashable, Sendable {
    public var titleId: String
    public var tmdbId: Int
    public var mediaType: MediaType
    public var title: String
    /// yyyy-MM-dd
    public var date: String
    /// "S03E04", "In theaters", or "Digital"
    public var label: String
    public var episodeName: String?

    public var id: String { "\(titleId)-\(date)-\(label)" }

    public init(titleId: String, tmdbId: Int, mediaType: MediaType, title: String, date: String, label: String, episodeName: String? = nil) {
        self.titleId = titleId
        self.tmdbId = tmdbId
        self.mediaType = mediaType
        self.title = title
        self.date = date
        self.label = label
        self.episodeName = episodeName
    }
}

extension WatchlistService {
    /// everything landing between today and `days` from now for tracked titles. tv episodes come from the
    /// season episode list so every episode in the window shows, not only the next one.
    public func calendarEvents(days: Int = 30) async throws -> [CalendarEvent] {
        let start = today
        let end = DateText.addDays(start, days)
        func inWindow(_ d: String?) -> Bool { d.map { $0 >= start && $0 <= end } ?? false }
        var events: [CalendarEvent] = []

        for t in try titles() where !t.isStopped {
            switch t.mediaType {
            case .movie:
                guard t.watchedOn == nil else { continue }
                if inWindow(t.regionReleaseDate) {
                    events.append(CalendarEvent(titleId: t.id, tmdbId: t.tmdbId, mediaType: .movie, title: t.title,
                                                date: t.regionReleaseDate!, label: "In theaters"))
                }
                if inWindow(t.digitalReleaseDate), t.digitalReleaseDate != t.regionReleaseDate {
                    events.append(CalendarEvent(titleId: t.id, tmdbId: t.tmdbId, mediaType: .movie, title: t.title,
                                                date: t.digitalReleaseDate!, label: "Digital"))
                }
            case .tv:
                guard !t.allAvailable, let next = t.nextAir, inWindow(t.nextAirDate) else { continue }
                var found: [CalendarEvent] = []
                // read the season (and the following one, in case a new season starts in the window)
                for season in [next.season, next.season + 1] {
                    guard let client, let eps = try? await client.season(t.tmdbId, season).episodes else { continue }
                    for ep in eps {
                        guard let d = DateText.normalize(ep.airDate), inWindow(d) else { continue }
                        found.append(CalendarEvent(titleId: t.id, tmdbId: t.tmdbId, mediaType: .tv, title: t.title,
                                                   date: d, label: ep.ref.code, episodeName: ep.name))
                    }
                }
                if found.isEmpty, let d = t.nextAirDate {
                    found.append(CalendarEvent(titleId: t.id, tmdbId: t.tmdbId, mediaType: .tv, title: t.title,
                                               date: d, label: next.code))
                }
                events += found
            }
        }
        return events.sorted { ($0.date, $0.title, $0.label) < ($1.date, $1.title, $1.label) }
    }
}

// the last 30 days, for What's New

public struct RecentRelease: Hashable, Sendable {
    public var title: Title
    public var date: String
    /// "In theaters" or "Digital"
    public var label: String
}

public struct RecentEpisodes: Hashable, Sendable {
    public var title: Title
    public var episodes: [EpisodeRef]
    public var latest: String
}

public struct RecentStreaming: Hashable, Sendable {
    public var title: Title
    public var services: [String]
    public var date: String
}

public struct RecentActivity: Sendable {
    public var releases: [RecentRelease] = []
    public var episodes: [RecentEpisodes] = []
    public var streaming: [RecentStreaming] = []
    public init() {}
}

extension WatchlistService {
    /// what arrived for tracked titles in the last `days`: movie releases, aired episodes, and titles that
    /// came to your streaming services. episodes come from the cached season lists.
    public func recentActivity(days: Int = 30) async throws -> RecentActivity {
        let end = today
        let start = DateText.addDays(end, -days)
        func inWindow(_ d: String?) -> Bool { d.map { $0 >= start && $0 <= end } ?? false }
        var out = RecentActivity()
        let tracked = try titles().filter { !$0.isStopped }

        for t in tracked {
            switch t.mediaType {
            case .movie:
                // out to rent or buy in the window, or in theaters in the window with digital still to come
                if inWindow(t.digitalReleaseDate) {
                    out.releases.append(RecentRelease(title: t, date: t.digitalReleaseDate!, label: "Digital"))
                } else if inWindow(t.regionReleaseDate), (t.digitalReleaseDate ?? "9999") > end {
                    out.releases.append(RecentRelease(title: t, date: t.regionReleaseDate!, label: "In theaters"))
                }
            case .tv:
                guard inWindow(t.lastAiredDate), let season = t.lastAiredSeason, let client else { continue }
                var eps: [(EpisodeRef, String)] = []
                // the latest season, and the one before when the window reaches back into it
                for s in [season, season - 1] where s > 0 {
                    guard let list = try? await client.season(t.tmdbId, s).episodes else { continue }
                    for ep in list {
                        guard let d = DateText.normalize(ep.airDate), inWindow(d) else { continue }
                        eps.append((ep.ref, d))
                    }
                    if !(list.first.flatMap { DateText.normalize($0.airDate) }.map(inWindow) ?? false) { break }
                }
                if let latest = eps.map(\.1).max() {
                    out.episodes.append(RecentEpisodes(title: t, episodes: eps.map(\.0).sorted(), latest: latest))
                }
            }
        }

        let byKey = Dictionary(tracked.map { ("\($0.mediaType.rawValue)-\($0.tmdbId)", $0) }, uniquingKeysWith: { a, _ in a })
        var grouped: [String: RecentStreaming] = [:]
        for a in try db.streamingArrivals(since: start) {
            let key = "\(a.mediaType.rawValue)-\(a.tmdbId)"
            guard let t = byKey[key] else { continue }
            var item = grouped[key] ?? RecentStreaming(title: t, services: [], date: a.day)
            if !item.services.contains(a.service) { item.services.append(a.service) }
            item.date = max(item.date, a.day)
            grouped[key] = item
        }

        out.releases.sort { $0.date > $1.date }
        out.episodes.sort { $0.latest > $1.latest }
        out.streaming = grouped.values.sorted { $0.date > $1.date }
        return out
    }
}
