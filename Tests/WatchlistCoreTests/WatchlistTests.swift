import Foundation
import Testing
@testable import WatchlistCore

// mock transport

/// answers requests from canned json keyed by url path. no network is touched.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var routes: [String: [(Int, String)]] = [:]
    private(set) var requests: [URLRequest] = []

    func on(_ path: String, status: Int = 200, _ body: String) {
        lock.lock(); defer { lock.unlock() }
        routes["/3/" + path, default: []].append((status, body))
    }

    func count(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url?.path == "/3/" + path }.count
    }

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        let path = request.url!.path
        guard var queue = routes[path], !queue.isEmpty else {
            let r = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"status_message":"not mocked"}"#.utf8), r)
        }
        // the last response repeats so a route can be hit more than once
        let (status, body) = queue.count > 1 ? queue.removeFirst() : queue[0]
        routes[path] = queue
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                headerFields: status == 429 ? ["Retry-After": "0"] : nil)!
        return (Data(body.utf8), r)
    }
}

final class Clock: @unchecked Sendable {
    var date: Date
    init(_ day: String) { date = Clock.parse(day) }
    static func parse(_ day: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: day + " 12:00")!
    }
    func set(_ day: String) { date = Clock.parse(day) }
}

// fixtures

enum Fixture {
    static func movie(id: Int = 100, release usDate: String, digital: String? = nil, primary: String = "2026-01-01") -> String {
        var us = #"{"certification":"PG-13","note":"","release_date":"\#(usDate)T00:00:00.000Z","type":3}"#
        if let digital {
            us += #",{"certification":"","note":"","release_date":"\#(digital)T00:00:00.000Z","type":4}"#
        }
        return """
        {"id":\(id),"title":"Test Movie","release_date":"\(primary)","status":"Post Production","overview":"x","poster_path":"/p.jpg",
         "release_dates":{"results":[
           {"iso_3166_1":"GB","release_dates":[{"certification":"","note":"","release_date":"2025-12-01T00:00:00.000Z","type":3}]},
           {"iso_3166_1":"US","release_dates":[\(us)]}
         ]}}
        """
    }

    static func tv(id: Int = 200, last: (Int, Int, String)?, next: (Int, Int, String)?, seasons: [(Int, Int)]) -> String {
        func ep(_ e: (Int, Int, String)?) -> String {
            guard let e else { return "null" }
            return #"{"air_date":"\#(e.2)","episode_number":\#(e.1),"season_number":\#(e.0),"name":"Ep"}"#
        }
        let seasonJSON = seasons.map { #"{"season_number":\#($0.0),"episode_count":\#($0.1),"air_date":"2020-01-01","name":"Season \#($0.0)"}"# }
            .joined(separator: ",")
        return """
        {"id":\(id),"name":"Test Show","first_air_date":"2020-01-01","status":"Returning Series","in_production":true,
         "number_of_seasons":\(seasons.count),"overview":"y","poster_path":"/s.jpg",
         "seasons":[\(seasonJSON)],"last_episode_to_air":\(ep(last)),"next_episode_to_air":\(ep(next))}
        """
    }

    static let search = """
    {"page":1,"results":[
      {"id":100,"media_type":"movie","title":"Test Movie","release_date":"2026-03-01","overview":"x","poster_path":null},
      {"id":7,"media_type":"person","name":"Someone"},
      {"id":200,"media_type":"tv","name":"Test Show","first_air_date":"2020-01-01","overview":"y"}
    ],"total_pages":1,"total_results":3}
    """

    static let providers = """
    {"id":200,"results":{
      "US":{"link":"https://www.themoviedb.org/tv/200/watch?locale=US",
            "flatrate":[{"logo_path":"/b.jpg","provider_id":2,"provider_name":"Beta Stream","display_priority":5},
                        {"logo_path":"/a.jpg","provider_id":1,"provider_name":"Alpha Plus","display_priority":1}],
            "rent":[{"logo_path":"/r.jpg","provider_id":3,"provider_name":"Rent Store","display_priority":2}]},
      "GB":{"link":"x","flatrate":[{"logo_path":"/c.jpg","provider_id":9,"provider_name":"UK Only","display_priority":1}]}
    }}
    """
}

func makeService(_ mock: MockTransport, _ clock: Clock, config: AppConfig = AppConfig()) throws -> WatchlistService {
    let db = try Database.inMemory()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("watchlist-tests-\(UUID().uuidString)")
    let client = TMDBClient(apiKey: "test-key", db: db, transport: mock, minInterval: 0, backoffBase: 0, now: { clock.date })
    return WatchlistService(db: db, paths: AppPaths(dataDir: dir), config: config, client: client, now: { clock.date })
}

// release dates

@Suite struct ReleasePickerTests {
    func dates(_ json: String) throws -> ReleaseDates {
        try TMDBClient.decoder().decode(MovieDetails.self, from: Data(json.utf8)).releaseDates!
    }

    @Test func picksRegionTheatricalOverOtherCountries() throws {
        let rd = try dates(Fixture.movie(release: "2026-03-06", digital: "2026-04-01"))
        let us = ReleasePicker.pick(rd, region: "US", fallback: "2026-01-01")
        #expect(us.release == "2026-03-06")
        #expect(us.digital == "2026-04-01")
        let gb = ReleasePicker.pick(rd, region: "gb", fallback: nil)
        #expect(gb.release == "2025-12-01")
    }

    @Test func fallsBackToPrimaryWhenRegionMissing() throws {
        let rd = try dates(Fixture.movie(release: "2026-03-06"))
        #expect(ReleasePicker.pick(rd, region: "JP", fallback: "2026-01-01").release == "2026-01-01")
        #expect(ReleasePicker.pick(nil, region: "US", fallback: "").release == nil)
    }

    @Test func usesDigitalWhenNoTheatrical() throws {
        let json = """
        {"results":[{"iso_3166_1":"US","release_dates":[
          {"release_date":"2026-05-01T00:00:00.000Z","type":4},
          {"release_date":"2026-02-01T00:00:00.000Z","type":1}]}]}
        """
        let rd = try TMDBClient.decoder().decode(ReleaseDates.self, from: Data(json.utf8))
        #expect(ReleasePicker.pick(rd, region: "US", fallback: nil).release == "2026-05-01")
    }
}

// episode math

@Suite struct EpisodeMathTests {
    let seasons = [SeasonSummary(seasonNumber: 0, episodeCount: 3),
                   SeasonSummary(seasonNumber: 1, episodeCount: 3),
                   SeasonSummary(seasonNumber: 2, episodeCount: 8)]

    @Test func airedSkipsSpecialsAndFutureEpisodes() {
        let aired = EpisodeMath.aired(seasons: seasons, lastAired: EpisodeRef(season: 2, episode: 2))
        #expect(aired.count == 5)
        #expect(aired.first == EpisodeRef(season: 1, episode: 1))
        #expect(aired.last == EpisodeRef(season: 2, episode: 2))
    }

    @Test func noLastAiredMeansNothingAired() {
        #expect(EpisodeMath.aired(seasons: seasons, lastAired: nil).isEmpty)
    }

    @Test func upToCoversEarlierSeasons() {
        let list = EpisodeMath.upTo(EpisodeRef(season: 2, episode: 4), seasons: seasons)
        #expect(list.count == 7)
        #expect(!list.contains { $0.season == 0 })
    }

    @Test func episodeCodeFormat() {
        #expect(EpisodeRef(season: 1, episode: 9).code == "S01E09")
    }
}

// client

@Suite struct ClientTests {
    @Test func cachesResponsesWithinTTL() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-01")
        mock.on("tv/200", Fixture.tv(last: (1, 1, "2026-01-01"), next: nil, seasons: [(1, 3)]))
        let service = try makeService(mock, clock)
        _ = try await service.client!.tv(200)
        _ = try await service.client!.tv(200)
        #expect(mock.count("tv/200") == 1)
        clock.date = clock.date.addingTimeInterval(CacheTTL.details + 1)
        _ = try await service.client!.tv(200)
        #expect(mock.count("tv/200") == 2)
    }

    @Test func retriesAfter429() async throws {
        let mock = MockTransport()
        mock.on("tv/200", status: 429, "{}")
        mock.on("tv/200", Fixture.tv(last: nil, next: nil, seasons: []))
        let service = try makeService(mock, Clock("2026-02-01"))
        let show = try await service.client!.tv(200)
        #expect(show.name == "Test Show")
        #expect(mock.count("tv/200") == 2)
    }

    @Test func surfacesBadKey() async throws {
        let mock = MockTransport()
        mock.on("tv/200", status: 401, #"{"status_code":7,"status_message":"Invalid API key"}"#)
        let service = try makeService(mock, Clock("2026-02-01"))
        await #expect(throws: TMDBError.http(401, "Invalid API key")) {
            _ = try await service.client!.tv(200)
        }
    }

    @Test func sendsKeyAsQueryOrBearer() async throws {
        let mock = MockTransport()
        mock.on("search/multi", Fixture.search)
        let service = try makeService(mock, Clock("2026-02-01"))
        let results = try await service.search("test")
        #expect(results.map(\.id) == [100, 200])
        #expect(mock.requests[0].url!.query!.contains("api_key=test-key"))

        let db = try Database.inMemory()
        let bearer = TMDBClient(apiKey: "eyJhbGciOi.token", db: db, transport: mock, minInterval: 0)
        _ = try await bearer.search("test")
        let last = mock.requests.last!
        #expect(last.value(forHTTPHeaderField: "Authorization") == "Bearer eyJhbGciOi.token")
        #expect(!(last.url!.query ?? "").contains("api_key"))
    }

    @Test func providersForRegionOnly() async throws {
        let mock = MockTransport()
        mock.on("tv/200/watch/providers", Fixture.providers)
        let service = try makeService(mock, Clock("2026-02-01"))
        let info = try await service.client!.providers(.tv, 200, region: "US")
        #expect(info?.names(includeRentBuy: false) == ["Alpha Plus", "Beta Stream"])
        #expect(info?.names(includeRentBuy: true).last == "Rent Store (rent)")
        let none = try await service.client!.providers(.tv, 200, region: "FR")
        #expect(none == nil)
        #expect(mock.count("tv/200/watch/providers") == 1)
    }
}

// service flows

@Suite struct ServiceTests {
    @Test func movieReleaseFlaggedOnceWhenDateArrives() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-03-01")
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        let service = try makeService(mock, clock)
        let added = try await service.add(SearchResult(id: 100, mediaType: "movie", title: "Test Movie"))
        #expect(added.regionReleaseDate == "2026-03-06")
        #expect(!added.releaseFlagged)

        var report = try await service.check(force: true)
        #expect(report.releasedMovies.isEmpty)
        #expect(report.upcomingMovies.count == 1)

        clock.set("2026-03-07")
        report = try await service.check(force: true)
        #expect(report.releasedMovies.map(\.tmdbId) == [100])

        clock.set("2026-03-08")
        report = try await service.check(force: true)
        #expect(report.releasedMovies.isEmpty)
    }

    @Test func alreadyReleasedMovieIsNotReportedAsNew() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-06-01"))
        let service = try makeService(mock, Clock("2026-03-01"))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        let report = try await service.check(force: true)
        #expect(report.releasedMovies.isEmpty)
    }

    @Test func newEpisodesSinceLastCheckRespectWatched() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-01")
        mock.on("tv/200", Fixture.tv(last: (1, 2, "2026-01-25"), next: (1, 3, "2026-02-08"), seasons: [(1, 8)]))
        let service = try makeService(mock, clock)
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv", name: "Test Show"), caughtUp: true)
        #expect(try service.unwatchedAired(show).isEmpty)

        var report = try await service.check(force: true)
        #expect(report.showsWithUnwatched.isEmpty)
        #expect(report.upcomingEpisodes.count == 1)

        // a week later episode 3 has aired
        clock.set("2026-02-09")
        mock.routes["/3/tv/200"] = [(200, Fixture.tv(last: (1, 3, "2026-02-08"), next: (1, 4, "2026-02-15"), seasons: [(1, 8)]))]
        report = try await service.check(force: true)
        #expect(report.newEpisodeShows.count == 1)
        #expect(report.newEpisodeShows[0].newlyAired == [EpisodeRef(season: 1, episode: 3)])

        // watching it clears the unwatched list; the next check reports nothing new
        try service.setWatched(200, season: 1, episode: 3)
        report = try await service.check(force: true)
        #expect(report.showsWithUnwatched.isEmpty)
        #expect(!report.hasNews)
    }

    @Test func notCaughtUpShowsBacklogButNothingNew() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (2, 3, "2026-01-25"), next: nil, seasons: [(1, 10), (2, 10)]))
        let service = try makeService(mock, Clock("2026-02-01"))
        try await service.add(SearchResult(id: 200, mediaType: "tv"))
        let report = try await service.check(force: true)
        #expect(report.showsWithUnwatched.first?.unwatchedCount == 13)
        #expect(report.showsWithUnwatched.first?.firstUnwatched == EpisodeRef(season: 1, episode: 1))
        #expect(report.newEpisodeShows.isEmpty)
    }

    @Test func allAvailableTreatsListedEpisodesAsReleased() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-11-21")
        mock.on("tv/200", Fixture.tv(last: (1, 2, "2026-11-19"), next: (1, 3, "2026-11-26"), seasons: [(1, 3)]))
        let service = try makeService(mock, clock)
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        #expect(try service.unwatchedAired(show).count == 2)
        #expect(show.nextDate(today: service.today) == "2026-11-26")

        try service.setAllAvailable(show, true)
        let on = try service.resolve(200, .tv)
        #expect(try service.unwatchedAired(on).map(\.code) == ["S01E01", "S01E02", "S01E03"])
        #expect(on.nextDate(today: service.today) == nil)

        // no new-episode report for episodes that were already listed, and the override survives a refresh
        let report = try await service.check(force: true)
        #expect(report.newEpisodeShows.isEmpty)
        #expect(report.upcomingEpisodes.isEmpty)
        #expect(try service.resolve(200, .tv).allAvailable)

        let n = try await service.markAllUpTo(200, season: 1, episode: 3)
        #expect(n == 3)
        #expect(try service.unwatchedAired(try service.resolve(200, .tv)).isEmpty)
    }

    @Test func watchAllUpTo() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (2, 5, "2026-01-25"), next: nil, seasons: [(0, 2), (1, 10), (2, 10)]))
        let service = try makeService(mock, Clock("2026-02-01"))
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        let n = try await service.markAllUpTo(200, season: 2, episode: 2)
        #expect(n == 12)
        #expect(try service.unwatchedAired(show).map(\.code) == ["S02E03", "S02E04", "S02E05"])
    }

    @Test func removeAndAmbiguousIds() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(id: 100, release: "2026-03-06"))
        mock.on("tv/100", Fixture.tv(id: 100, last: (1, 1, "2026-01-01"), next: nil, seasons: [(1, 1)]))
        let service = try makeService(mock, Clock("2026-02-01"))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try await service.add(SearchResult(id: 100, mediaType: "tv"), caughtUp: true)
        #expect(throws: WatchlistError.self) { try service.remove(100) }
        try service.remove(100, .tv)
        #expect(try service.titles().map(\.mediaType) == [.movie])
        #expect(try service.db.watched(tmdbId: 100).isEmpty)
        #expect(throws: WatchlistError.self) { try service.remove(999) }
    }

    @Test func checkKeepsGoingWhenOneTitleFails() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        mock.on("tv/200", Fixture.tv(last: (1, 1, "2026-01-01"), next: nil, seasons: [(1, 1)]))
        let service = try makeService(mock, Clock("2026-02-10"))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try await service.add(SearchResult(id: 200, mediaType: "tv"))
        mock.routes["/3/tv/200"] = [(500, #"{"status_message":"boom"}"#)]
        let report = try await service.check(force: true)
        #expect(report.errors.count == 1)
        #expect(report.upcomingMovies.count == 1)
        #expect(service.lastReport?.errors.count == 1)
    }
}

// outputs

@Suite struct OutputTests {
    @Test func digestWritesMarkdownWithAttribution() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-03-01")
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        mock.on("tv/200", Fixture.tv(last: (1, 2, "2026-02-25"), next: nil, seasons: [(1, 8)]))
        mock.on("movie/100/watch/providers", #"{"id":100,"results":{}}"#)
        mock.on("tv/200/watch/providers", Fixture.providers)
        let service = try makeService(mock, clock, config: AppConfig(region: "US", streamingEnabled: true))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try await service.add(SearchResult(id: 200, mediaType: "tv"))
        clock.set("2026-03-07")
        let report = try await service.check(force: true)
        let (url, text) = try service.writeDigest(report)

        #expect(url.lastPathComponent == "digest.md")
        #expect(url.deletingLastPathComponent().lastPathComponent == "outputs")
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(text.contains("| Test Movie | 2026 | 2026-03-06 | - |"))
        #expect(text.contains("Alpha Plus, Beta Stream"))
        #expect(text.contains("TMDB"))
        #expect(text.contains("JustWatch"))
        #expect(!text.contains("\u{2014}"))
    }

    @Test func digestOmitsJustWatchWhenStreamingOff() {
        let r = CheckReport(checkedAt: Date(), previousCheck: nil)
        let text = Digest.markdown(r, config: AppConfig())
        #expect(text.contains("None. You are caught up."))
        #expect(!text.contains("JustWatch"))
    }

    @Test func csvEscapesFields() {
        let csv = TextTable.csv(header: ["a", "b"], rows: [["x, y", "say \"hi\""]])
        #expect(csv == "a,b\n\"x, y\",\"say \"\"hi\"\"\"\n")
    }

    @Test func envParsing() {
        let parsed = APIKeyStore.parseEnv("# comment\nexport TMDB_API_KEY=\"abc123\"\nOTHER=1\n")
        #expect(parsed["TMDB_API_KEY"] == "abc123")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wl-env-\(UUID().uuidString)")
        let paths = AppPaths(dataDir: dir)
        #expect(APIKeyStore.resolve(paths, environment: [:]) == nil)
        #expect(APIKeyStore.resolve(paths, environment: ["TMDB_API_KEY": "fromenv"]) == "fromenv")
        try? APIKeyStore.save("saved-key", paths)
        #expect(APIKeyStore.resolve(paths, environment: [:]) == "saved-key")
    }
}

// reviews

@Suite struct ReviewTests {
    func tempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func config() -> AppConfig {
        var c = AppConfig()
        c.obsidianFilmFolder = "Culture/Film"
        c.obsidianTVFolder = "Culture/Television"
        c.obsidianIndexFolder = "Culture/Indexes"
        return c
    }

    @Test func starsAndNumbers() {
        #expect(ObsidianNote.stars(4.5) == "★★★★½")
        #expect(ObsidianNote.stars(0.5) == "½")
        #expect(ObsidianNote.stars(5) == "★★★★★")
        #expect(ObsidianNote.stars(nil) == "")
        #expect(ObsidianNote.number(4) == "4")
        #expect(ObsidianNote.number(3.5) == "3.5")
    }

    @Test func filenamesMatchVaultHabits() {
        #expect(ObsidianNote.filename("Alien: Romulus") == "Alien - Romulus")
        #expect(ObsidianNote.filename("Face/Off") == "Face-Off")
        #expect(ObsidianNote.filename("What? Now") == "What Now")
    }

    @Test func ratingDeltaFormula() {
        #expect(ObsidianNote.ratingDelta(rating: 4.5, rottenTomatoes: "97%") == -7)
        #expect(ObsidianNote.ratingDelta(rating: 2, rottenTomatoes: "95%") == -55)
        #expect(ObsidianNote.ratingDelta(rating: 4, rottenTomatoes: nil) == nil)
    }

    @Test func movieMarkdownMatchesTemplate() {
        let r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "Sinners", rating: 4.5, finishedOn: "2025-05-02",
                       body: "Loved it.", connectedTo: "Knives Out", seriesIndex: 2)
        let md = ObsidianNote.markdown(r, imdbId: "tt31193180",
                                       ratings: ExternalRatings(imdbRating: "7.6", imdbVotes: "288,689", metascore: "84", rottenTomatoes: "97%"))
        #expect(md == """
        ---
        type: Film
        rating: 4.5
        stars: ★★★★½
        finished_on: 2025-05-02
        connected_to: "[[Knives Out]]"
        film_series_index: 2
        rewatch: false
        imdb_id: tt31193180
        imdb_link: https://www.imdb.com/title/tt31193180/
        imdb_rating: '7.6'
        imdb_votes: 288,689
        metascore: '84'
        rotten_tomatoes: 97%
        my_rating_delta: -7
        watchlist_id: movie-1-0
        ---
        # Sinners

        Loved it.

        """)
    }

    @Test func seasonMarkdownOmitsImdbFields() {
        let r = Review(tmdbId: 2, mediaType: .tv, season: 3, noteTitle: "Silo - Season 3", rating: 1.5,
                       finishedOn: "2026-09-05", connectedTo: "Silo")
        let md = ObsidianNote.markdown(r)
        #expect(md.contains("type: Television\nrating: 1.5\nstars: ★½\nfinished_on: 2026-09-05\nconnected_to: \"[[Silo]]\"\nfilm_series_index:\nrewatch: false\nwatchlist_id: tv-2-3\n---\n# Silo - Season 3\n"))
        #expect(!md.contains("imdb"))
    }

    @Test func seasonDraftDefaultsToLastCheckedOffDay() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-01")
        mock.on("tv/200", Fixture.tv(last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)]))
        let service = try makeService(mock, clock, config: config())
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv", name: "Test Show"))
        clock.set("2026-02-03")
        try service.setWatched(200, season: 1, episode: 1)
        clock.set("2026-02-05")
        try service.setWatched(200, season: 1, episode: 3)
        clock.set("2026-02-20")
        let draft = try service.review(for: show, season: 1)
        #expect(draft.noteTitle == "Test Show - Season 1")
        #expect(draft.finishedOn == "2026-02-05")
        #expect(draft.connectedTo == "Test Show")
    }

    @Test func miniseriesDraftSkipsSeasonSuffix() async throws {
        let mock = MockTransport()
        let mini = Fixture.tv(id: 300, last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)])
            .replacingOccurrences(of: "\"in_production\":true,", with: "\"in_production\":false,\"type\":\"Miniseries\",")
        mock.on("tv/300", mini)
        mock.on("tv/200", Fixture.tv(last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)]))
        let service = try makeService(mock, Clock("2026-02-01"))
        let show = try await service.add(SearchResult(id: 300, mediaType: "tv"))
        #expect(show.seriesType == "Miniseries")
        #expect(try service.review(for: show, season: 1).noteTitle == "Test Show")
        let regular = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        #expect(try service.review(for: regular, season: 1).noteTitle == "Test Show - Season 1")

        // before a refresh stores the type, a lone season named Miniseries is enough
        var legacy = regular
        legacy.seriesType = nil
        try service.db.upsertTitle(legacy)
        try service.db.replaceSeasons(tmdbId: 200, [SeasonSummary(seasonNumber: 1, episodeCount: 3, name: "Miniseries")])
        #expect(try service.review(for: legacy, season: 1).noteTitle == "Test Show")
    }

    @Test func movieDraftUsesWatchedDay() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-03-10")
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        let service = try makeService(mock, clock)
        let movie = try await service.add(SearchResult(id: 100, mediaType: "movie"))
        #expect(try service.review(for: movie).finishedOn == "2026-03-10")
        try service.setMovieWatched(movie, on: "2026-03-08")
        let updated = try service.resolve(100, .movie)
        #expect(try service.review(for: updated).finishedOn == "2026-03-08")
        // refreshing from tmdb keeps the watched day
        try await service.refresh(updated, ttl: 0)
        #expect(try service.resolve(100, .movie).watchedOn == "2026-03-08")
    }

    @Test func sendWritesNoteIndexAndRefusesOverwrite() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)]))
        let service = try makeService(mock, Clock("2026-02-01"), config: config())
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        let vault = try tempVault()

        var draft = try service.review(for: show, season: 1)
        draft.rating = 4
        draft.body = "Great season."
        try service.saveReview(draft)

        let (url, sent) = try await service.sendReview(draft, vault: vault)
        #expect(url.path.hasSuffix("Culture/Television/Test Show - Season 1.md"))
        #expect(sent.exportPath == "Culture/Television/Test Show - Season 1.md")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Great season."))
        let index = vault.appendingPathComponent("Culture/Indexes/Test Show.md")
        #expect(try String(contentsOf: index, encoding: .utf8) == "---\ntype: Television\n---\n# Test Show\n")

        // resending the same review updates it in place
        var edited = sent
        edited.body = "Even better on reflection."
        _ = try await service.sendReview(edited, vault: vault)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Even better"))

        // a different review aimed at an existing note is refused unless overwrite is set
        let other = Review(tmdbId: 999, mediaType: .tv, season: 1, noteTitle: "Test Show - Season 1")
        await #expect(throws: ReviewError.noteExists(path: "Culture/Television/Test Show - Season 1.md", editedSince: false)) {
            _ = try await service.sendReview(other, vault: vault)
        }
        _ = try await service.sendReview(other, overwrite: true, vault: vault)
    }

    @Test func movieSendFetchesImdbAndOmdb() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-05-02").replacingOccurrences(of: "\"poster_path\":\"/p.jpg\",", with: "\"poster_path\":\"/p.jpg\",\"imdb_id\":\"tt31193180\","))
        let service = try makeService(mock, Clock("2026-02-01"), config: config())
        let movie = try await service.add(SearchResult(id: 100, mediaType: "movie"))
        let omdbTransport = MockTransport()
        omdbTransport.routes["/"] = [(200, #"{"Response":"True","imdbRating":"7.6","imdbVotes":"288,689","Metascore":"84","Ratings":[{"Source":"Internet Movie Database","Value":"7.6/10"},{"Source":"Rotten Tomatoes","Value":"97%"}]}"#)]
        let omdb = OMDbClient(apiKey: "k", db: service.db, transport: omdbTransport)
        var draft = try service.review(for: movie)
        draft.rating = 4.5
        let (url, _) = try await service.sendReview(draft, omdb: omdb, vault: try tempVault())
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(url.lastPathComponent == "Test Movie.md")
        #expect(text.contains("imdb_link: https://www.imdb.com/title/tt31193180/"))
        #expect(text.contains("rotten_tomatoes: 97%\nmy_rating_delta: -7"))
    }

    @Test func renamedNoteIsFoundByIdAndUpdatedInPlace() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)]))
        let service = try makeService(mock, Clock("2026-02-01"), config: config())
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        let vault = try tempVault()
        var draft = try service.review(for: show, season: 1)
        draft.body = "First take."
        let (url, sent) = try await service.sendReview(draft, vault: vault)

        // rename and move the note in "obsidian"
        let movedDir = vault.appendingPathComponent("Culture/Television/Done")
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let renamed = movedDir.appendingPathComponent("Test Show.md")
        try FileManager.default.moveItem(at: url, to: renamed)

        let opened = try service.openURL(for: sent, vault: vault)
        #expect(opened.review.exportPath == "Culture/Television/Done/Test Show.md")
        #expect(opened.review.noteTitle == "Test Show")
        #expect(opened.url.absoluteString.contains("Done/Test%20Show.md"))

        var edited = opened.review
        edited.body = "Second take."
        let (url2, _) = try await service.sendReview(edited, vault: vault)
        #expect(url2.path == renamed.path)
        #expect(try String(contentsOf: renamed, encoding: .utf8).contains("Second take."))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func relinkStampsIdIntoExistingNote() throws {
        let service = try makeService(MockTransport(), Clock("2026-02-01"), config: config())
        let vault = try tempVault()
        let dir = vault.appendingPathComponent("Culture/Television")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let note = dir.appendingPathComponent("Sample Show.md")
        try "---\ntype: Television\nrating: 3\n---\n# Sample Show\n\nBody.\n".write(to: note, atomically: true, encoding: .utf8)

        let r = Review(tmdbId: 4242, mediaType: .tv, season: 1, noteTitle: "Sample Show - Season 1",
                       exportedAt: "2026-01-01T00:00:00Z", exportPath: "Culture/Television/Sample Show - Season 1.md")
        #expect(throws: ReviewError.noteNotFound) { _ = try service.openURL(for: r, vault: vault) }
        let linked = try service.relinkNote(r, file: note, vault: vault)
        #expect(linked.exportPath == "Culture/Television/Sample Show.md")
        #expect(try String(contentsOf: note, encoding: .utf8) == (ObsidianNote.tidy("---\ntype: Television\nrating: 3\nwatchlist_id: tv-4242-1\n---\n# Sample Show\n\nBody.\n", type: .tv) ?? ""))
        #expect(try service.openURL(for: linked, vault: vault).review.exportPath == "Culture/Television/Sample Show.md")
    }

    @Test func missingVaultIsReported() async throws {
        let service = try makeService(MockTransport(), Clock("2026-02-01"))
        let r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "X")
        await #expect(throws: ReviewError.vaultMissing("/nonexistent/vault")) {
            _ = try await service.sendReview(r, vault: URL(fileURLWithPath: "/nonexistent/vault"))
        }
    }
}

// import from obsidian

@Suite struct ImportTests {
    func vault(_ notes: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("import-vault-\(UUID().uuidString)")
        for (path, text) in notes {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return root
    }

    func config() -> AppConfig {
        var c = AppConfig()
        c.obsidianFilmFolder = "Culture/Film"
        c.obsidianTVFolder = "Culture/Television"
        return c
    }

    @Test func parsesNamesSeasonsAndYears() {
        #expect(NoteImport.splitSeason("Silo - Season 3") == ("Silo", 3))
        #expect(NoteImport.splitSeason("You Season 2") == ("You", 2))
        #expect(NoteImport.splitSeason("Adolescence") == ("Adolescence", 1))
        #expect(NoteImport.splitYear("A Christmas Carol (2019)").name == "A Christmas Carol")
        #expect(NoteImport.splitYear("A Christmas Carol (2019)").year == 2019)
        #expect(NoteImport.normalize("Dune - Part Two") == NoteImport.normalize("Dune: Part Two"))
        #expect(NoteImport.normalize("Deadpool and Wolverine") == NoteImport.normalize("Deadpool & Wolverine"))
        #expect(NoteImport.normalize("Shogun") == NoteImport.normalize("Shōgun"))
    }

    @Test func candidateReadsFrontmatterAndBody() {
        let text = "---\nconnected_to: '[[Knives Out]]'\nfilm_series_index: 3\nfinished_on: 2025-12-29\nimdb_id: tt14364480\nrating: 3\nrewatch: false\nstars: \"\\u2605\\u2605\\u2605\"\ntype: Film\n---\n# Wake Up Dead Man\n\nFun one.\n\nSecond paragraph.\n"
        let c = NoteImport.candidate(relativePath: "Culture/Film/Wake Up Dead Man.md", text: text, mediaType: .movie)
        #expect(c.noteName == "Wake Up Dead Man")
        #expect(c.imdbId == "tt14364480")
        #expect(c.rating == 3)
        #expect(c.finishedOn == "2025-12-29")
        #expect(c.connectedTo == "Knives Out")
        #expect(c.seriesIndex == 3)
        #expect(c.body == "Fun one.\n\nSecond paragraph.")
    }

    @Test func updateKeepsExistingPropertiesWatchlistLeavesBlank() {
        let existing = "---\ntype: Film\nrating: 4.5\nimdb_id: tt1\nimdb_rating: '7.6'\nrotten_tomatoes: 97%\nmy_rating_delta: -7\ntags:\n  - favorite\n---\n# X\n\nold\n"
        let r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "X", rating: 4, finishedOn: "2025-05-02", body: "new")
        let merged = ObsidianNote.merge(generated: ObsidianNote.markdown(r, imdbId: "tt1"), existing: existing, rating: 4)
        #expect(merged.contains("rating: 4\n"))
        #expect(merged.contains("imdb_rating: '7.6'"))
        #expect(merged.contains("rotten_tomatoes: 97%"))
        #expect(merged.contains("my_rating_delta: -17"))
        #expect(merged.contains("tags:\n  - favorite"))
        #expect(merged.hasSuffix("# X\n\nnew\n"))
        #expect(!merged.contains("old"))
    }

    @Test func matchesStampsAndAddsRunningShows() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-01")
        mock.on("find/tt0075314", #"{"movie_results":[{"id":103,"title":"Taxi Driver","release_date":"1976-02-08","popularity":20}],"tv_results":[]}"#)
        mock.on("search/movie", #"{"page":1,"results":[{"id":500,"title":"Cube","release_date":"1997-09-09","popularity":30},{"id":501,"title":"Cube","release_date":"2021-10-22","popularity":20}]}"#)
        mock.on("search/tv", #"{"page":1,"results":[{"id":200,"name":"Test Show","first_air_date":"2020-01-01","popularity":50}]}"#)
        mock.on("tv/200", Fixture.tv(last: (2, 8, "2026-01-20"), next: nil, seasons: [(1, 6), (2, 8)]))
        let notes = [
            "Culture/Film/Taxi Driver.md": "---\ntype: Film\nrating: 5\nfinished_on: 2024-01-01\nimdb_id: tt0075314\n---\n# Taxi Driver\n\nClassic.\n",
            "Culture/Film/Cube.md": "---\ntype: Film\nrating: 3\nfinished_on: 2020-05-05\n---\n# Cube\n\nBoxy.\n",
            "Culture/Television/Test Show - Season 1.md": "---\ntype: Television\nrating: 4\nfinished_on: 2025-03-01\nconnected_to: \"[[Test Show]]\"\n---\n# Test Show - Season 1\n\nGood.\n",
            "Culture/Television/Test Show - Season 5.md": "---\ntype: Television\nrating: 2\nfinished_on: 2025-09-01\n---\n# Test Show - Season 5\n\nNope.\n",
        ]
        let root = try vault(notes)
        let service = try makeService(mock, clock, config: config())

        let scanned = try service.scanVaultForImport(vault: root)
        #expect(scanned.count == 4)
        let matched = try await service.matchImport(scanned)
        func c(_ name: String) -> ImportCandidate { matched.first { $0.noteName == name }! }
        #expect(c("Taxi Driver").status == .ready)
        #expect(c("Taxi Driver").match?.via == "imdb id")
        // the 2021 cube came out after the watch date, so the 1997 one is the clear match
        #expect(c("Cube").status == .ready)
        #expect(c("Cube").match?.tmdbId == 500)
        #expect(c("Test Show - Season 1").status == .ready)
        // the show only has two seasons
        #expect(c("Test Show - Season 5").status == .check)
        #expect(!c("Test Show - Season 5").include)

        let summary = try await service.applyImport(matched, addRunningShows: true, vault: root)
        #expect(summary.imported == 3)
        #expect(summary.stamped == 3)
        #expect(summary.skipped == 1)
        #expect(summary.showsAdded == ["Test Show"])
        #expect(summary.backup.map { FileManager.default.fileExists(atPath: $0.path) } == true)

        let taxi = try String(contentsOf: root.appendingPathComponent("Culture/Film/Taxi Driver.md"), encoding: .utf8)
        #expect(taxi == (ObsidianNote.tidy("---\ntype: Film\nrating: 5\nfinished_on: 2024-01-01\nimdb_id: tt0075314\nwatchlist_id: movie-103-0\n---\n# Taxi Driver\n\nClassic.\n", type: .movie) ?? ""))
        let untouched = try String(contentsOf: root.appendingPathComponent("Culture/Television/Test Show - Season 5.md"), encoding: .utf8)
        #expect(!untouched.contains("watchlist_id"))

        let reviews = try service.reviews()
        #expect(reviews.count == 3)
        let season = reviews.first { $0.id == "tv-200-1" }!
        #expect(season.body == "Good.")
        #expect(season.connectedTo == "Test Show")
        #expect(season.exportPath == "Culture/Television/Test Show - Season 1.md")
        #expect(try service.openURL(for: season, vault: root).review.exportPath == season.exportPath)

        // the running show is on the watchlist, watched through season 1, with season 2 as the backlog
        let show = try service.resolve(200, .tv)
        #expect(try service.unwatchedAired(show).count == 8)
        #expect(try service.db.lastWatchedDay(tmdbId: 200, season: 1) == "2025-03-01")
        // movies are not added to the watchlist
        #expect(try service.titles().count == 1)

        // a second scan sees the imported notes as already linked
        let again = try await service.matchImport(try service.scanVaultForImport(vault: root))
        #expect(again.filter { $0.status == .alreadyLinked }.count == 3)
    }

    @Test func ambiguousAndUndatedTitlesNeedACheck() async throws {
        let mock = MockTransport()
        mock.on("search/movie", #"{"page":1,"results":[{"id":1,"title":"Obsession","release_date":"2026-01-01","popularity":10},{"id":2,"title":"Obsession","release_date":"1976-08-01","popularity":8}]}"#)
        let root = try vault(["Culture/Film/Obsession.md": "---\ntype: Film\nfinished_on: 2026-06-01\n---\n# Obsession\n"])
        let service = try makeService(mock, Clock("2026-07-01"), config: config())
        let matched = try await service.matchImport(try service.scanVaultForImport(vault: root))
        #expect(matched[0].status == .check)
        let fixed = service.rematch(matched[0], to: SearchResult(id: 2, mediaType: "movie", title: "Obsession", releaseDate: "1976-08-01"))
        #expect(fixed.status == .ready && fixed.include && fixed.reviewId == "movie-2-0")
    }

    @Test func fixingToAnAlreadyMatchedTitleIsFlaggedAndNeverStamped() async throws {
        let mock = MockTransport()
        mock.on("find/tt1", #"{"movie_results":[{"id":9,"title":"Knives","release_date":"2025-12-12","popularity":5}],"tv_results":[]}"#)
        mock.on("search/movie", #"{"page":1,"results":[]}"#)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dup-vault-\(UUID().uuidString)")
        for (p, t) in ["Culture/Film/Knives A.md": "---\nimdb_id: tt1\n---\n# A\n", "Culture/Film/Knives B.md": "---\n---\n# B\n"] {
            let u = root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try t.write(to: u, atomically: true, encoding: .utf8)
        }
        var c = AppConfig(); c.obsidianFilmFolder = "Culture/Film"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        var matched = try await service.matchImport(try service.scanVaultForImport(vault: root))
        let b = matched.firstIndex { $0.noteName == "Knives B" }!
        matched[b] = service.rematch(matched[b], to: SearchResult(id: 9, mediaType: "movie", title: "Knives"))
        matched = try service.flagDuplicates(matched)
        #expect(matched[b].status == .duplicate && !matched[b].include)

        // even if forced back on, apply refuses to stamp a second note with the same id
        matched[b].include = true
        matched[b].status = .ready
        let summary = try await service.applyImport(matched, addRunningShows: false, backup: false, vault: root)
        #expect(summary.stamped == 1)
        #expect(summary.errors.contains { $0.hasPrefix("Knives B: skipped") })
        #expect(!(try String(contentsOf: root.appendingPathComponent("Culture/Film/Knives B.md"), encoding: .utf8)).contains("watchlist_id"))
    }
}

// renaming on import

@Suite struct RenameTests {
    @Test func rewriteKeepsFoldersHeadingsAndAliases() {
        let text = "See [[Borat 2]], [[borat 2|the sequel]], [[Personal/Film/Borat 2#Ending]], ![[Borat 2]], but not [[Borat 20]] or [[Not Borat 2]]."
        let (out, n) = NoteRename.rewrite(text, from: "Borat 2", to: "Borat Subsequent Moviefilm")
        #expect(n == 4)
        #expect(out == "See [[Borat Subsequent Moviefilm]], [[Borat Subsequent Moviefilm|the sequel]], [[Personal/Film/Borat Subsequent Moviefilm#Ending]], ![[Borat Subsequent Moviefilm]], but not [[Borat 20]] or [[Not Borat 2]].")
    }

    @Test func suggestedNameKeepsSeasonSuffix() {
        let movie = NoteImport.candidate(relativePath: "F/Borat 2.md", text: "", mediaType: .movie)
        #expect(NoteRename.suggestedName(for: movie, title: "Borat Subsequent Moviefilm: Delivery") == "Borat Subsequent Moviefilm - Delivery")
        let season = NoteImport.candidate(relativePath: "T/Cabinet of Curiosities - Season 1.md", text: "", mediaType: .tv)
        #expect(NoteRename.suggestedName(for: season, title: "Guillermo del Toro's Cabinet of Curiosities") == "Guillermo del Toro's Cabinet of Curiosities - Season 1")
        let mini = NoteImport.candidate(relativePath: "T/Fyre Fest.md", text: "", mediaType: .tv)
        #expect(NoteRename.suggestedName(for: mini, title: "FYRE") == "FYRE")
    }

    @Test func importRenamesNoteAndUpdatesLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rename-vault-\(UUID().uuidString)")
        let notes = [
            "Culture/Film/Borat 2.md": "---\ntype: Film\nrating: 3.5\nfinished_on: 2020-10-30\n---\n# Borat 2\n\nVery nice.\n",
            "Journal/2020-10-30.md": "Watched [[Borat 2]] tonight. Also [[Borat 2|the sequel]].\n",
            "Culture/Film/Dune.md": "---\ntype: Film\n---\n# Dune\n",
            "Culture/Indexes/Dune.md": "---\ntype: Film\n---\n# Dune\n",
            "Journal/dune.md": "Loved [[Dune]].\n",
            "Culture/Film/Taken.md": "---\ntype: Film\n---\n# Taken\n",
        ]
        for (p, t) in notes {
            let u = root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try t.write(to: u, atomically: true, encoding: .utf8)
        }
        var c = AppConfig()
        c.obsidianFilmFolder = "Culture/Film"
        c.obsidianTVFolder = "Culture/Television"
        let mock = MockTransport()
        mock.on("search/movie", #"{"page":1,"results":[]}"#)
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        var matched = try await service.matchImport(try service.scanVaultForImport(vault: root))
        func idx(_ n: String) -> Int { matched.firstIndex { $0.noteName == n }! }
        matched[idx("Borat 2")] = service.rematch(matched[idx("Borat 2")], to: SearchResult(id: 574451, mediaType: "movie", title: "Borat Subsequent Moviefilm"), renameTo: "Borat Subsequent Moviefilm")
        matched[idx("Dune")] = service.rematch(matched[idx("Dune")], to: SearchResult(id: 438631, mediaType: "movie", title: "Dune"), renameTo: "Dune Part One")
        matched[idx("Taken")] = service.rematch(matched[idx("Taken")], to: SearchResult(id: 8681, mediaType: "movie", title: "Taken"), renameTo: "Dune Part One")

        let summary = try await service.applyImport(matched, addRunningShows: false, vault: root)
        let renamedURL = root.appendingPathComponent("Culture/Film/Borat Subsequent Moviefilm.md")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Culture/Film/Borat 2.md").path))
        #expect(try String(contentsOf: renamedURL, encoding: .utf8) == (ObsidianNote.tidy("---\ntype: Film\nrating: 3.5\nfinished_on: 2020-10-30\nwatchlist_id: movie-574451-0\n---\n# Borat Subsequent Moviefilm\n\nVery nice.\n", type: .movie) ?? ""))
        #expect(try String(contentsOf: root.appendingPathComponent("Journal/2020-10-30.md"), encoding: .utf8)
                == "Watched [[Borat Subsequent Moviefilm]] tonight. Also [[Borat Subsequent Moviefilm|the sequel]].\n")
        #expect(summary.linksUpdated == 2)

        // dune shares its name with an index note, so its links are left alone
        #expect(try String(contentsOf: root.appendingPathComponent("Journal/dune.md"), encoding: .utf8) == "Loved [[Dune]].\n")
        #expect(summary.errors.contains { $0.contains("another note is also named Dune") })
        // taken cannot take a name that is already used
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Culture/Film/Taken.md").path))
        #expect(summary.errors.contains { $0.hasPrefix("Taken: not renamed") })

        let borat = try service.reviews().first { $0.tmdbId == 574451 }!
        #expect(borat.noteTitle == "Borat Subsequent Moviefilm")
        #expect(borat.exportPath == "Culture/Film/Borat Subsequent Moviefilm.md")
        #expect(summary.backup != nil)
    }
}


// ratings backfill

@Suite struct FillRatingsTests {
    @Test func setPropertiesFillsBlanksAndAppendsMissing() {
        let text = "---\ntype: Film\nrating: 3\nimdb_rating:\nmetascore: '70'\n---\n# X\n\nBody.\n"
        let (out, changed) = ObsidianNote.setProperties(text, [("imdb_rating", "'7.1'"), ("metascore", "'99'"), ("rotten_tomatoes", "80%")], overwrite: false)
        #expect(out == "---\ntype: Film\nrating: 3\nimdb_rating: '7.1'\nmetascore: '70'\nrotten_tomatoes: 80%\n---\n# X\n\nBody.\n")
        #expect(changed == ["imdb_rating", "rotten_tomatoes"])
        let (refreshed, _) = ObsidianNote.setProperties(text, [("metascore", "'99'")], overwrite: true)
        #expect(refreshed.contains("metascore: '99'"))
    }

    @Test func fillsMissingRatingsWithoutTouchingCompleteNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fill-vault-\(UUID().uuidString)")
        let notes = [
            "Film/Blank.md": "---\ntype: Film\nrating: 3\nimdb_id:\nimdb_rating:\nrotten_tomatoes:\nmy_rating_delta:\nwatchlist_id: movie-100-0\n---\n# Blank\n\nText.\n",
            "Film/Done.md": "---\ntype: Film\nrating: 4\nimdb_id: tt2\nimdb_rating: '8.0'\nimdb_votes: 10\nmetascore: '80'\nrotten_tomatoes: 90%\nmy_rating_delta: -10\nwatchlist_id: movie-200-0\n---\n# Done\n",
        ]
        for (p, t) in notes {
            let u = root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try t.write(to: u, atomically: true, encoding: .utf8)
        }
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-01-01").replacingOccurrences(of: "\"poster_path\":\"/p.jpg\",", with: "\"poster_path\":\"/p.jpg\",\"imdb_id\":\"tt1\","))
        var c = AppConfig(); c.obsidianFilmFolder = "Film"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        for (id, title) in [(100, "Blank"), (200, "Done")] {
            try service.saveReview(Review(tmdbId: id, mediaType: .movie, noteTitle: title, exportedAt: "2026-01-01T00:00:00Z", exportPath: "Film/\(title).md"))
        }
        let omdbTransport = MockTransport()
        omdbTransport.routes["/"] = [(200, #"{"Response":"True","imdbRating":"7.2","imdbVotes":"1,234","Metascore":"N/A","Ratings":[{"Source":"Rotten Tomatoes","Value":"85%"}]}"#)]
        let omdb = OMDbClient(apiKey: "k", db: service.db, transport: omdbTransport)

        let dry = try await service.fillRatings(dryRun: true, omdb: omdb, vault: root)
        #expect(dry.updated == ["Blank"])
        #expect(!(try String(contentsOf: root.appendingPathComponent("Film/Blank.md"), encoding: .utf8)).contains("7.2"))

        let s = try await service.fillRatings(omdb: omdb, vault: root)
        #expect(s.updated == ["Blank"])
        #expect(s.alreadyComplete == 1)
        let blank = try String(contentsOf: root.appendingPathComponent("Film/Blank.md"), encoding: .utf8)
        #expect(blank == (ObsidianNote.tidy("---\ntype: Film\nrating: 3\nimdb_id: tt1\nimdb_rating: '7.2'\nrotten_tomatoes: 85%\nmy_rating_delta: -25\nwatchlist_id: movie-100-0\nimdb_link: https://www.imdb.com/title/tt1/\nimdb_votes: 1,234\n---\n# Blank\n\nText.\n", type: .movie) ?? ""))
        let done = try String(contentsOf: root.appendingPathComponent("Film/Done.md"), encoding: .utf8)
        #expect(done == notes["Film/Done.md"])
    }
}

// sync from obsidian

@Suite struct SyncTests {
    func setup() async throws -> (WatchlistService, URL, Review, URL) {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (1, 3, "2026-01-25"), next: nil, seasons: [(1, 3)]))
        var c = AppConfig(); c.obsidianFilmFolder = "Film"; c.obsidianTVFolder = "TV"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("sync-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        var draft = try service.review(for: show, season: 1)
        draft.rating = 3
        draft.body = "First take."
        let (url, sent) = try await service.sendReview(draft, vault: vault)
        return (service, vault, sent, url)
    }

    func editInObsidian(_ url: URL, _ change: (String) -> String) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        try change(text).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: url.path)
    }

    @Test func untouchedNoteIsInSync() async throws {
        let (service, vault, sent, _) = try await setup()
        let r = try service.syncReview(sent, vault: vault)
        #expect(r.state == .inSync && !r.pulled)
    }

    @Test func obsidianEditsArePulledIn() async throws {
        let (service, vault, sent, url) = try await setup()
        try editInObsidian(url) {
            $0.replacingOccurrences(of: "rating: 3\n", with: "rating: 4.5\n")
              .replacingOccurrences(of: "First take.", with: "Second take, much better.")
              .replacingOccurrences(of: "rewatch: false", with: "rewatch: true")
        }
        let summary = try service.syncReviewsFromObsidian(vault: vault)
        #expect(summary.pulled == ["Test Show - Season 1"])
        let stored = try service.db.review(tmdbId: 200, mediaType: .tv, season: 1)!
        #expect(stored.rating == 4.5)
        #expect(stored.body == "Second take, much better.")
        #expect(stored.rewatch)

        // updating from watchlist now writes over the pulled version without a conflict prompt
        var edited = stored
        edited.body = "Third take."
        _ = try await service.sendReview(edited, vault: vault)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("Third take.") && text.contains("rating: 4.5"))
    }

    @Test func renamedNoteUpdatesTitleAndPath() async throws {
        let (service, vault, sent, url) = try await setup()
        let renamed = url.deletingLastPathComponent().appendingPathComponent("Test Show.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        let r = try service.syncReview(sent, index: try service.noteIndex(vault: vault), vault: vault)
        #expect(r.review.noteTitle == "Test Show")
        #expect(r.review.exportPath == "TV/Test Show.md")
    }

    @Test func unsentWatchlistEditsAreNotOverwritten() async throws {
        let (service, vault, sent, _) = try await setup()
        var local = sent
        local.body = "Draft edit in Watchlist."
        try service.saveReview(local, markEdited: true)
        let saved = try service.db.review(tmdbId: 200, mediaType: .tv, season: 1)!
        let r = try service.syncReview(saved, vault: vault)
        #expect(r.state == .inSync && !r.pulled)
        #expect(try service.db.review(tmdbId: 200, mediaType: .tv, season: 1)!.body == "Draft edit in Watchlist.")
    }

    @Test func editsOnBothSidesAreAConflictUntilChosen() async throws {
        let (service, vault, sent, url) = try await setup()
        var local = sent
        local.body = "Draft edit in Watchlist."
        try service.saveReview(local, markEdited: true)
        try editInObsidian(url) { $0.replacingOccurrences(of: "First take.", with: "Obsidian edit.") }
        let saved = try service.db.review(tmdbId: 200, mediaType: .tv, season: 1)!
        #expect(try service.syncReview(saved, vault: vault).state == .conflict)
        #expect(try service.syncReviewsFromObsidian(vault: vault).conflicts == ["Test Show - Season 1"])
        let forced = try service.syncReview(saved, force: true, vault: vault)
        #expect(forced.pulled && forced.review.body == "Obsidian edit.")
        #expect(try service.syncReview(forced.review, vault: vault).state == .inSync)
    }

    @Test func deletedNoteIsMissing() async throws {
        let (service, vault, sent, url) = try await setup()
        try FileManager.default.removeItem(at: url)
        let summary = try service.syncReviewsFromObsidian(vault: vault)
        #expect(summary.missing == ["Test Show - Season 1"])
        #expect(summary.states[sent.id] == .missing)
        #expect(try service.db.review(tmdbId: 200, mediaType: .tv, season: 1) != nil)
    }
}


// series index

@Suite struct SeriesTests {
    @Test func ensurePropertyGoesAfterConnectedTo() {
        let text = "---\ntype: Film\nconnected_to: \"[[Dune]]\"\nrating: 4\n---\n# Dune\n"
        #expect(ObsidianNote.ensureProperty(text, key: "film_series_index", after: "connected_to")
                == "---\ntype: Film\nconnected_to: \"[[Dune]]\"\nfilm_series_index:\nrating: 4\n---\n# Dune\n")
        #expect(ObsidianNote.ensureProperty("---\nfilm_series_index: 2\n---\n", key: "film_series_index") == nil)
    }

    @Test func positionCountsReleasedFilmsInOrder() async throws {
        let mock = MockTransport()
        mock.on("movie/2", #"{"id":2,"title":"Part Two","belongs_to_collection":{"id":9,"name":"Dune Collection"}}"#)
        mock.on("movie/5", #"{"id":5,"title":"Solo","belongs_to_collection":null}"#)
        mock.on("collection/9", #"{"id":9,"name":"Dune Collection","parts":[{"id":3,"title":"Part Three","release_date":"2026-12-18"},{"id":2,"title":"Part Two","release_date":"2024-02-27"},{"id":1,"title":"Part One","release_date":"2021-09-15"}]}"#)
        let service = try makeService(mock, Clock("2026-11-22"))
        let pos = try await service.seriesPosition(tmdbId: 2)
        #expect(pos?.collection == "Dune")
        #expect(pos?.index == 2)
        #expect(pos?.of == 2)
        #expect(try await service.seriesPosition(tmdbId: 5) == nil)
    }
}


// stop watching

@Suite struct StopWatchingTests {
    @Test func stoppedShowsKeepProgressAndSkipChecks() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-01")
        mock.on("tv/200", Fixture.tv(last: (2, 2, "2026-01-25"), next: (2, 3, "2026-02-08"), seasons: [(1, 3), (2, 8)]))
        let service = try makeService(mock, clock)
        let show = try await service.add(SearchResult(id: 200, mediaType: "tv"))
        try await service.markAllUpTo(200, season: 1, episode: 3)

        let stopped = try await service.setStopped(200, .tv, stopped: true)
        #expect(stopped.stoppedOn == "2026-02-01")
        #expect(try service.db.watched(tmdbId: 200).count == 3)

        // new episodes air while stopped: no report, and the show is not refreshed
        clock.set("2026-02-20")
        mock.routes["/3/tv/200"] = [(200, Fixture.tv(last: (2, 5, "2026-02-15"), next: nil, seasons: [(1, 3), (2, 8)]))]
        let calls = mock.count("tv/200")
        let report = try await service.check(force: true)
        #expect(report.showsWithUnwatched.isEmpty && report.upcomingEpisodes.isEmpty)
        #expect(mock.count("tv/200") == calls)

        // resuming refreshes, keeps progress, and shows the backlog without counting it as new
        let resumed = try await service.setStopped(200, .tv, stopped: false)
        #expect(resumed.stoppedOn == nil)
        #expect(try service.unwatchedAired(resumed).count == 5)
        let after = try await service.check(force: true)
        #expect(after.showsWithUnwatched.first?.unwatchedCount == 5)
        #expect(after.newEpisodeShows.isEmpty)
        _ = show
    }
}


// insights

@Suite struct InsightsTests {
    @Test func pointsJoinNoteScoresAndGenres() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("insight-vault-\(UUID().uuidString)")
        let notes = [
            "Film/A.md": "---\ntype: Film\nrating: 4.5\nimdb_rating: '7.6'\nrotten_tomatoes: 97%\nwatchlist_id: movie-1-0\n---\n# A\n",
            "Film/B.md": "---\ntype: Film\nrating: 2\nimdb_rating:\nrotten_tomatoes:\nwatchlist_id: movie-2-0\n---\n# B\n",
            "Film/C.md": "---\ntype: Film\nrating:\nimdb_rating: '6.0'\nwatchlist_id: movie-3-0\n---\n# C\n",
        ]
        for (p, t) in notes {
            let u = root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try t.write(to: u, atomically: true, encoding: .utf8)
        }
        let mock = MockTransport()
        mock.on("movie/1", #"{"id":1,"title":"A","genres":[{"id":27,"name":"Horror"},{"id":53,"name":"Thriller"}]}"#)
        var c = AppConfig(); c.obsidianFilmFolder = "Film"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        for (id, t) in [(1, "A"), (2, "B"), (3, "C")] {
            try service.saveReview(Review(tmdbId: id, mediaType: .movie, noteTitle: t, exportedAt: "2026-01-01T00:00:00Z", exportPath: "Film/\(t).md"))
        }
        let points = try await service.ratingPoints(vault: root)
        #expect(points.count == 1)
        let a = points[0]
        #expect(a.genres == ["Horror", "Thriller"])
        #expect(a.mine == 90)
        #expect(a.external(.rottenTomatoes) == 97)
        #expect(a.external(.imdb) == 76)
        #expect(a.delta(.rottenTomatoes) == -7)
        #expect(abs((a.delta(.imdb) ?? 0) - 14) < 0.001)
    }
}


// watched movies are not upcoming

@Suite struct WatchedMovieTests {
    @Test func watchedMovieDropsOutOfUpcoming() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2026-10-16", digital: "2026-11-24"))
        let service = try makeService(mock, Clock("2026-11-20"))
        let movie = try await service.add(SearchResult(id: 100, mediaType: "movie"))
        #expect(movie.nextDate(today: service.today) == "2026-11-24")

        // a sent review marks it watched on the review date
        try service.saveReview(Review(tmdbId: 100, mediaType: .movie, noteTitle: "Test Movie", finishedOn: "2026-10-18",
                                      exportedAt: "2026-10-18T00:00:00Z", exportPath: "Film/Test Movie.md"))
        #expect(try service.markReviewedMoviesWatched() == 1)
        let watched = try service.resolve(100, .movie)
        #expect(watched.watchedOn == "2026-10-18")
        #expect(watched.nextDate(today: service.today) == nil)
    }
}


// named seasons on import

@Suite struct NamedSeasonTests {
    @Test func showDashSeasonNameMapsToThatSeason() async throws {
        let mock = MockTransport()
        mock.on("search/tv", #"{"page":1,"results":[{"id":46648,"name":"True Detective","first_air_date":"2014-01-12","popularity":40}]}"#)
        mock.on("tv/46648", """
        {"id":46648,"name":"True Detective","seasons":[{"season_number":1,"episode_count":8,"name":"Season 1"},{"season_number":4,"episode_count":6,"name":"Night Country"}],"last_episode_to_air":{"season_number":4,"episode_number":6,"air_date":"2024-02-18"}}
        """)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("named-vault-\(UUID().uuidString)")
        let u = root.appendingPathComponent("TV/True Detective - Night Country.md")
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\ntype: Television\nfinished_on: 2024-02-19\n---\n# True Detective - Night Country\n".write(to: u, atomically: true, encoding: .utf8)
        var c = AppConfig(); c.obsidianTVFolder = "TV"; c.obsidianFilmFolder = "Film"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        let matched = try await service.matchImport(try service.scanVaultForImport(vault: root))
        #expect(matched[0].status == .ready)
        #expect(matched[0].season == 4)
        #expect(matched[0].reviewId == "tv-46648-4")
    }
}


// library history

@Suite struct LibraryTests {
    @Test func addingAReviewedShowKeepsReviewedSeasonsWatched() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (3, 8, "2026-01-25"), next: nil, seasons: [(1, 8), (2, 8), (3, 8)]))
        let service = try makeService(mock, Clock("2026-02-01"))
        try service.saveReview(Review(tmdbId: 200, mediaType: .tv, season: 2, noteTitle: "Test Show - Season 2",
                                      finishedOn: "2025-06-01", exportedAt: "2025-06-01T00:00:00Z", exportPath: "TV/Test Show - Season 2.md"))
        let show = try await service.addFromHistory(.tv, 200)
        #expect(try service.unwatchedAired(show).count == 8)
        #expect(try service.db.lastWatchedDay(tmdbId: 200, season: 2) == "2025-06-01")

        mock.on("movie/100", Fixture.movie(release: "2025-01-01"))
        try service.saveReview(Review(tmdbId: 100, mediaType: .movie, noteTitle: "Test Movie", finishedOn: "2025-03-01",
                                      exportedAt: "2025-03-01T00:00:00Z", exportPath: "Film/Test Movie.md"))
        let movie = try await service.addFromHistory(.movie, 100)
        #expect(movie.watchedOn == "2025-03-01")
    }
}

// calendar

@Suite struct CalendarTests {
    @Test func monthIncludesEveryEpisodeAndMovieDates() async throws {
        let mock = MockTransport()
        mock.on("tv/200", Fixture.tv(last: (2, 1, "2026-11-15"), next: (2, 2, "2026-11-22"), seasons: [(1, 3), (2, 6)]))
        mock.on("tv/200/season/2", """
        {"season_number":2,"episodes":[
          {"air_date":"2026-11-15","episode_number":1,"season_number":2,"name":"One"},
          {"air_date":"2026-11-22","episode_number":2,"season_number":2,"name":"Two"},
          {"air_date":"2026-11-29","episode_number":3,"season_number":2,"name":"Three"},
          {"air_date":"2026-12-06","episode_number":4,"season_number":2,"name":"Four"},
          {"air_date":"2026-12-27","episode_number":5,"season_number":2,"name":"Five"}]}
        """)
        mock.on("movie/100", Fixture.movie(release: "2026-12-05", digital: "2027-02-01"))
        mock.on("movie/101", Fixture.movie(id: 101, release: "2026-10-01", digital: "2026-12-10"))
        let service = try makeService(mock, Clock("2026-11-20"))
        try await service.add(SearchResult(id: 200, mediaType: "tv"))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        let watched = try await service.add(SearchResult(id: 101, mediaType: "movie"))

        var events = try await service.calendarEvents(days: 30)
        #expect(events.map(\.label) == ["S02E02", "S02E03", "In theaters", "S02E04", "Digital"])
        #expect(events.first?.date == "2026-11-22")

        // watched movies and stopped titles drop out
        try service.setMovieWatched(watched, on: "2026-11-01")
        try await service.setStopped(200, .tv, stopped: true)
        events = try await service.calendarEvents(days: 30)
        #expect(events.map(\.label) == ["In theaters"])
    }
}


// unlinked notes

@Suite struct UnlinkedNoteTests {
    @Test func unlinkedNotesAreListedAndCanBeLinked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unlinked-vault-\(UUID().uuidString)")
        for (p, t) in ["Film/Linked.md": "---\nwatchlist_id: movie-1-0\n---\n# Linked\n",
                       "Film/Loose.md": "---\ntype: Film\nrating: 3\nfinished_on: 2025-01-01\n---\n# Loose\n\nText.\n"] {
            let u = root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try t.write(to: u, atomically: true, encoding: .utf8)
        }
        var c = AppConfig(); c.obsidianFilmFolder = "Film"; c.obsidianTVFolder = "TV"
        let service = try makeService(MockTransport(), Clock("2026-02-01"), config: c)
        let loose = try service.unlinkedNotes(vault: root)
        #expect(loose.map(\.noteName) == ["Loose"])
        let id = try await service.linkNote(loose[0], to: SearchResult(id: 77, mediaType: "movie", title: "Loose"), vault: root)
        #expect(id == "movie-77-0")
        #expect(try service.unlinkedNotes(vault: root).isEmpty)
        let review = try service.db.review(tmdbId: 77, mediaType: .movie, season: 0)
        #expect(review?.rating == 3 && review?.body == "Text.")
    }
}


// imdb lookups in the title picker

@Suite struct IMDbLinkTests {
    @Test func imdbLinksAndIdsAreRecognized() async throws {
        #expect(NoteImport.imdbId(in: "https://www.imdb.com/title/tt35522483/?ref_=fn_t_1") == "tt35522483")
        #expect(NoteImport.imdbId(in: "tt0075314") == "tt0075314")
        #expect(NoteImport.imdbId(in: "Nirvana the Band") == nil)
        let mock = MockTransport()
        mock.on("find/tt35522483", #"{"movie_results":[{"id":1154538,"title":"Nirvanna the Band the Show the Movie","release_date":"2026-02-02"}],"tv_results":[]}"#)
        let service = try makeService(mock, Clock("2026-11-22"))
        let results = try await service.searchForLink("https://www.imdb.com/title/tt35522483/")
        #expect(results.map(\.id) == [1154538])
        #expect(results.first?.kind == .movie)
    }
}


// tidy properties

@Suite struct TidyTests {
    @Test func tidyAddsMissingAndReordersWithoutTouchingValues() {
        let old = "---\nconnected_to: '[[Knives Out]]'\nfilm_series_index: 2\nfinished_on: 2022-12-24\nimdb_id: tt11564570\nrating: 4\nstars: \"\\u2605\\u2605\\u2605\\u2605\"\ntags:\n  - mystery\ntype: Film\nwatchlist_id: movie-661374-0\n---\n# Glass Onion\n\nText.\n"
        let out = ObsidianNote.tidy(old, type: .movie)!
        #expect(out == "---\ntype: Film\nrating: 4\nstars: \"\\u2605\\u2605\\u2605\\u2605\"\nfinished_on: 2022-12-24\nconnected_to: '[[Knives Out]]'\nfilm_series_index: 2\nrewatch: false\nimdb_id: tt11564570\nimdb_link:\nimdb_rating:\nimdb_votes:\nmetascore:\nrotten_tomatoes:\nmy_rating_delta:\ntags:\n  - mystery\nwatchlist_id: movie-661374-0\n---\n# Glass Onion\n\nText.\n")
        #expect(ObsidianNote.tidy(out, type: .movie) == nil)
    }

    @Test func tvNotesGetTheShorterSetAndNoBlankId() {
        let tv = "---\ntype: Television\nrating: 4\nstars: ★★★★\nfinished_on: 2025-03-01\nconnected_to:\nfilm_series_index:\n---\n# Show - Season 1\n"
        #expect(ObsidianNote.tidy(tv, type: .tv) == "---\ntype: Television\nrating: 4\nstars: ★★★★\nfinished_on: 2025-03-01\nconnected_to:\nfilm_series_index:\nrewatch: false\n---\n# Show - Season 1\n")
    }

    @Test func fillRatingsWritesInStandardOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-fill-\(UUID().uuidString)")
        let u = root.appendingPathComponent("Film/New.md")
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\ntype: Film\nrating: 3\nstars: ★★★\nfinished_on: 2026-01-01\nconnected_to:\nfilm_series_index:\nrewatch: false\nwatchlist_id: movie-100-0\n---\n# New\n".write(to: u, atomically: true, encoding: .utf8)
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-01-01").replacingOccurrences(of: "\"poster_path\":\"/p.jpg\",", with: "\"poster_path\":\"/p.jpg\",\"imdb_id\":\"tt1\","))
        var c = AppConfig(); c.obsidianFilmFolder = "Film"
        let service = try makeService(mock, Clock("2026-02-01"), config: c)
        try service.saveReview(Review(tmdbId: 100, mediaType: .movie, noteTitle: "New", exportedAt: "2026-01-01T00:00:00Z", exportPath: "Film/New.md"))
        let omdbT = MockTransport()
        omdbT.routes["/"] = [(200, #"{"Response":"True","imdbRating":"7.0","imdbVotes":"10","Metascore":"60","Ratings":[]}"#)]
        _ = try await service.fillRatings(omdb: OMDbClient(apiKey: "k", db: service.db, transport: omdbT), vault: root)
        let keys = ObsidianNote.parse(try String(contentsOf: u, encoding: .utf8)).properties.map(\.key)
        #expect(keys == ObsidianNote.standardKeys(.movie))
    }
}

@Test func tidyDropsBlankLinesAfterProperties() {
    let note = "---\ntype: Film\nrating: 3\nstars: ★★★\nfinished_on:\nconnected_to:\nfilm_series_index:\nrewatch: false\nimdb_id:\nimdb_link:\nimdb_rating:\nimdb_votes:\nmetascore:\nrotten_tomatoes:\nmy_rating_delta:\nwatchlist_id: movie-1-0\n---\n\n  \n# Title\n\n    indented text\n"
    let out = ObsidianNote.tidy(note, type: .movie)
    #expect(out?.contains("---\n# Title\n\n    indented text\n") == true)
    #expect(ObsidianNote.tidy(out ?? "", type: .movie) == nil)
}

@Test func movieWithBrokenReleaseDatesStillAdds() async throws {
    let mock = MockTransport()
    // tmdb fails the release dates call three times, then the plain details call works
    mock.routes["/3/movie/100"] = [(500, #"{"status_message":"Internal error"}"#), (500, #"{"status_message":"Internal error"}"#),
                                   (500, #"{"status_message":"Internal error"}"#), (200, Fixture.movie(release: "1985-11-01"))]
    let service = try makeService(mock, Clock("2026-02-10"))
    let t = try await service.add(SearchResult(id: 100, mediaType: "movie"))
    #expect(t.title.isEmpty == false)
    #expect(mock.count("movie/100") == 4)
}

@Test func serverErrorIsRetried() async throws {
    let mock = MockTransport()
    mock.routes["/3/tv/200"] = [(503, "{}"), (200, Fixture.tv(last: (1, 1, "2026-01-01"), next: nil, seasons: [(1, 1)]))]
    let service = try makeService(mock, Clock("2026-02-10"))
    _ = try await service.add(SearchResult(id: 200, mediaType: "tv"))
    #expect(mock.count("tv/200") == 2)
}

// streaming alerts

@Suite struct StreamingAlertTests {
    static func providers(_ ids: [(Int, String)]) -> String {
        let list = ids.map { #"{"provider_id":\#($0.0),"provider_name":"\#($0.1)","display_priority":1}"# }.joined(separator: ",")
        return #"{"id":100,"results":{"US":{"link":"x","flatrate":[\#(list)]}}}"#
    }

    @Test func announcesOnceWhenATitleArrivesOnYourService() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-10")
        mock.on("movie/100", Fixture.movie(release: "2025-06-01"))
        mock.routes["/3/movie/100/watch/providers"] = [(200, Self.providers([(337, "Disney Plus")])),
                                                       (200, Self.providers([(337, "Disney Plus"), (8, "Netflix")]))]
        var config = AppConfig()
        config.myServices = [8]
        let service = try makeService(mock, clock, config: config)
        try await service.add(SearchResult(id: 100, mediaType: "movie"))

        // first look records where it is without an alert
        #expect(try await service.check(force: true).newlyStreaming.isEmpty)
        // a day later it is on netflix
        clock.set("2026-02-11")
        let report = try await service.check(force: true)
        #expect(report.newlyStreaming.map(\.services) == [["Netflix"]])
        // the arrival is kept with its day, for What's New
        let arrivals = try service.db.streamingArrivals(since: "2026-01-01")
        #expect(arrivals.map(\.service) == ["Netflix"])
        #expect(arrivals.first?.day == "2026-02-11")
        // and it is not announced again
        clock.set("2026-02-12")
        #expect(try await service.check(force: true).newlyStreaming.isEmpty)
    }

    @Test func aServiceAddedLaterStartsQuietly() async throws {
        let mock = MockTransport()
        let clock = Clock("2026-02-10")
        mock.on("movie/100", Fixture.movie(release: "2025-06-01"))
        mock.on("movie/100/watch/providers", Self.providers([(8, "Netflix")]))
        var config = AppConfig()
        config.myServices = [337]
        let service = try makeService(mock, clock, config: config)
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        _ = try await service.check(force: true)

        // netflix joins the list while the movie is already on it: no alert for something already there
        service.config.myServices = [337, 8]
        clock.set("2026-02-11")
        #expect(try await service.check(force: true).newlyStreaming.isEmpty)
    }

    @Test func knowsWhichTitlesAreOnYourServices() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-06-01"))
        mock.on("movie/101", Fixture.movie(id: 101, release: "2025-06-01"))
        mock.on("movie/100/watch/providers", Self.providers([(8, "Netflix"), (337, "Disney Plus")]))
        mock.on("movie/101/watch/providers", Self.providers([(15, "Hulu")]))
        var config = AppConfig()
        config.myServices = [8, 337]
        let service = try makeService(mock, Clock("2026-02-10"), config: config)
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try await service.add(SearchResult(id: 101, mediaType: "movie"))
        // the first look records where each title is, names included, though nothing is announced
        _ = try await service.check(force: true)

        let on = try service.db.titlesOnServices(service.config.myServices)
        #expect(on.keys.sorted() == ["movie-100"])
        #expect(Set(on["movie-100"] ?? []) == ["Netflix", "Disney Plus"])
        // a service taken off the list stops counting right away, before the next check
        #expect(try service.db.titlesOnServices([337])["movie-100"] == ["Disney Plus"])
        #expect(try service.db.titlesOnServices([]).isEmpty)
    }

    @Test func providerButtonsSearchTheService() {
        #expect(ServiceLinks.search(provider: "Netflix", title: "Fallout")?.absoluteString
                == "https://www.netflix.com/search?q=Fallout")
        // variants and channels go where they are watched
        #expect(ServiceLinks.search(provider: "Netflix Standard with Ads", title: "x")?.host == "www.netflix.com")
        #expect(ServiceLinks.search(provider: "Paramount+ Amazon Channel", title: "x")?.host == "www.amazon.com")
        #expect(ServiceLinks.search(provider: "Paramount Plus Apple TV Channel", title: "x")?.host == "tv.apple.com")
        #expect(ServiceLinks.search(provider: "Peacock Premium Plus", title: "x")?.path == "/watch/search")
        // titles with spaces and ampersands stay one query value
        #expect(ServiceLinks.search(provider: "Hulu", title: "Mike & Nick & Nick & Alice")?.absoluteString
                == "https://www.hulu.com/search?q=Mike%20%26%20Nick%20%26%20Nick%20%26%20Alice")
        // a service without a working search falls back
        #expect(ServiceLinks.search(provider: "Kanopy", title: "x") == nil)
        #expect(ServiceLinks.search(provider: "Max", title: "x") == nil)
        #expect(ServiceLinks.search(provider: "Disney Plus", title: "x") == nil)
    }

    @Test func watchedMoviesAndStoppedTitlesAreSkipped() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2025-06-01"))
        mock.on("movie/100/watch/providers", Self.providers([(8, "Netflix")]))
        var config = AppConfig()
        config.myServices = [8]
        let service = try makeService(mock, Clock("2026-02-10"), config: config)
        let t = try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try service.setMovieWatched(t, on: "2026-02-01")
        _ = try await service.check(force: true)
        #expect(mock.count("movie/100/watch/providers") == 0)
    }

    @Test func oldReportsWithoutStreamingStillLoad() throws {
        let json = #"{"checkedAt":"2026-02-10T12:00:00Z","releasedMovies":[],"upcomingMovies":[],"showsWithUnwatched":[],"upcomingEpisodes":[],"providers":{},"errors":[],"region":"US"}"#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let r = try d.decode(CheckReport.self, from: Data(json.utf8))
        #expect(r.newlyStreaming.isEmpty)
    }
}

// assistant

@Suite struct AssistantTests {
    func run(_ lines: [String]) throws -> (ReplyAccumulator, String) {
        var acc = ReplyAccumulator()
        var text = ""
        for line in lines { if let e = SSE.event(fromLine: line), let t = try acc.apply(e) { text += t } }
        return (acc, text)
    }

    @Test func rebuildsThinkingTextAndToolCalls() throws {
        let (acc, text) = try run([
            "event: message_start", #"data: {"type":"message_start","message":{"model":"claude-opus-5-5"}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig123"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Let me "}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"check."}}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"search_tmdb","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"query\": \"Sev"}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"erance\"}"}}"#,
            #"data: {"type":"content_block_stop","index":2}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":40}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        #expect(text == "Let me check.")
        #expect(acc.model == "claude-opus-5-5")
        #expect(acc.stopReason == "tool_use")
        #expect(acc.blocks.first?["signature"] as? String == "sig123")
        #expect(acc.toolCalls.count == 1)
        #expect(acc.toolCalls.first?.input["query"] as? String == "Severance")
        #expect(acc.invalidToolInputs.isEmpty)
    }

    @Test func badToolJSONIsCaughtNotRun() throws {
        let (acc, _) = try run([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_2","name":"search_tmdb","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\": \"Sev"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
        ])
        #expect(acc.invalidToolInputs["toolu_2"] == #"{"query": "Sev"#)
    }

    @Test func refusalAndStreamErrors() throws {
        let (acc, _) = try run([#"data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"}}}"#])
        #expect(acc.stopReason == "refusal")
        #expect(acc.refusalCategory == "cyber")
        #expect(throws: AssistantError.stream("Overloaded")) {
            _ = try run([#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#])
        }
    }

    @Test func fallbackDropsDeclinedThinkingButKeepsTheMarker() throws {
        let (acc, _) = try run([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":"a"}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":"Partial"}}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-5"}}}"#,
            #"data: {"type":"content_block_start","index":3,"content_block":{"type":"thinking","thinking":"","signature":"b"}}"#,
            #"data: {"type":"content_block_start","index":4,"content_block":{"type":"text","text":"Answer"}}"#,
        ])
        #expect(acc.historyContent.map { $0["type"] as? String } == ["text", "fallback", "thinking", "text"])
    }

    @Test func systemPromptListsRatingsHighestFirst() {
        func review(_ id: Int, _ name: String, _ rating: Double?) -> Review {
            Review(tmdbId: id, mediaType: .movie, season: 0, noteTitle: name, rating: rating, finishedOn: "2024-05-01",
                   body: "", rewatch: false, updatedAt: "2024-05-01T00:00:00Z")
        }
        let prompt = TasteProfile.systemPrompt(reviews: [review(1, "Low", 1.5), review(2, "High", 5), review(3, "Unrated", nil)],
                                               watchlist: [], services: ["Netflix"], region: "US", today: "2026-11-24")
        #expect(prompt.contains("Their ratings (2, highest first):\n5/5 High (movie, 2024)\n1.5/5 Low (movie, 2024)\n"))
        #expect(prompt.contains("Their streaming services: Netflix."))
        #expect(!prompt.contains("Unrated"))
    }
}

@Suite struct ChatStoreTests {
    @Test func savesRenamesAndClears() throws {
        let db = try Database.inMemory()
        var c = SavedChat(id: "a", title: "What to watch tonight", system: "sys", messages: "[]", items: "[]",
                          createdAt: "2026-11-24T10:00:00Z", updatedAt: "2026-11-24T10:00:00Z")
        try db.saveChat(c)
        try db.saveChat(SavedChat(id: "b", title: "Older", system: "s", messages: "[]", items: "[]",
                                  createdAt: "2026-11-23T10:00:00Z", updatedAt: "2026-11-23T10:00:00Z"))
        #expect(try db.chatSummaries().map(\.id) == ["a", "b"])

        // the user's name sticks; a later automatic name does not replace it
        try db.renameChat("a", to: "Friday movie", byUser: true)
        try db.renameChat("a", to: "Auto name", byUser: false)
        #expect(try db.chat("a")?.title == "Friday movie")
        #expect(try db.chat("a")?.renamed == true)

        // saving more messages keeps the name
        c.messages = #"[{"role":"user"}]"#
        c.title = "Friday movie"
        c.renamed = true
        c.updatedAt = "2026-11-24T11:00:00Z"
        try db.saveChat(c)
        #expect(try db.chat("a")?.messages == #"[{"role":"user"}]"#)

        try db.deleteChat("b")
        #expect(try db.chatSummaries().count == 1)
        try db.deleteAllChats()
        #expect(try db.chatSummaries().isEmpty)
    }
}

@Suite struct RecentActivityTests {
    @Test func listsTheLastThirtyDays() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2026-02-01"))
        mock.on("movie/101", Fixture.movie(id: 101, release: "2025-06-01"))
        mock.on("tv/200", Fixture.tv(last: (2, 2, "2026-02-08"), next: nil, seasons: [(1, 3), (2, 2)]))
        mock.on("tv/200/season/2", #"{"episodes":[{"air_date":"2026-01-25","episode_number":1,"season_number":2,"name":"A"},{"air_date":"2026-02-08","episode_number":2,"season_number":2,"name":"B"}]}"#)
        mock.on("tv/200/season/1", #"{"episodes":[{"air_date":"2025-03-01","episode_number":1,"season_number":1,"name":"Old"}]}"#)
        let service = try makeService(mock, Clock("2026-02-10"))
        try await service.add(SearchResult(id: 100, mediaType: "movie"))
        try await service.add(SearchResult(id: 101, mediaType: "movie"))
        try await service.add(SearchResult(id: 200, mediaType: "tv"))

        let recent = try await service.recentActivity(days: 30)
        // the movie from last june is outside the window
        #expect(recent.releases.map(\.title.tmdbId) == [100])
        #expect(recent.episodes.first?.episodes == [EpisodeRef(season: 2, episode: 1), EpisodeRef(season: 2, episode: 2)])
        #expect(recent.episodes.first?.latest == "2026-02-08")
        #expect(recent.streaming.isEmpty)
    }

    @Test func aMovieMovesFromTheatersToDigital() async throws {
        let mock = MockTransport()
        // in theaters, digital not out yet
        mock.on("movie/100", Fixture.movie(release: "2026-02-01", digital: "2026-03-01"))
        // in theaters and then digital, both in the window
        mock.on("movie/101", Fixture.movie(id: 101, release: "2026-01-15", digital: "2026-02-05"))
        // in theaters in the window, digital already out before it (an older digital date)
        mock.on("movie/102", Fixture.movie(id: 102, release: "2026-02-03", digital: "2025-12-01"))
        let service = try makeService(mock, Clock("2026-02-10"))
        for id in [100, 101, 102] { try await service.add(SearchResult(id: id, mediaType: "movie")) }

        let recent = try await service.recentActivity(days: 30)
        let labels = Dictionary(uniqueKeysWithValues: recent.releases.map { ($0.title.tmdbId, $0.label) })
        #expect(labels == [100: "In theaters", 101: "Digital"])
        #expect(recent.releases.first { $0.title.tmdbId == 101 }?.date == "2026-02-05")
    }
}
