import Foundation
import Observation
import WatchlistCore

// state for the iphone app. the same database layout and service as the mac app; icloud keeps them in step.

enum PhoneStatus: String, CaseIterable, Identifiable {
    case all = "All", toWatch = "To Watch", waiting = "Waiting", watched = "Watched", stopped = "Stopped"
    var id: String { rawValue }
}

@MainActor
@Observable
final class PhoneModel {
    static let shared = PhoneModel()

    var service: WatchlistService?
    var cloud: CloudSync?
    var syncStatus = CloudSync.Status()
    var titles: [Title] = []
    var unwatched: [String: Int] = [:]
    var watched: [String: Set<EpisodeRef>] = [:]
    /// the latest day an episode of each show was checked off
    var lastWatchedDays: [String: String] = [:]
    /// reviews written here, by review id
    var reviews: [String: PhoneReview] = [:]
    var hasKey = false
    var checking = false
    var lastChecked: Date?
    var errorMessage: String?
    /// your streaming services and country, synced from the mac through icloud
    var myServices: [Int] = []
    var region = "US"
    var includeRentBuy = false
    /// titles on your services as of the last check, with the services' names
    var onServices: [String: [String]] = [:]
    /// episodes, streaming arrivals and releases from the last 30 days, for What's New
    var recent = RecentActivity()

    var today: String { DateText.day(Date()) }

    init() {
        open()
    }

    func open() {
        do {
            let s = try WatchlistService.standard()
            service = s
            hasKey = s.client != nil
            lastChecked = s.lastCheck
            useConfig(s.config)
            reload()
            startSync(s)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        defer { cloud?.pushLocalChanges() }
        guard let service else { return }
        do {
            titles = try service.titles()
            var counts: [String: Int] = [:]
            var seen: [String: Set<EpisodeRef>] = [:]
            for t in titles where t.mediaType == .tv {
                counts[t.id] = t.isStopped ? 0 : try service.unwatchedAired(t).count
                seen[t.id] = try service.db.watched(tmdbId: t.tmdbId)
            }
            unwatched = counts
            watched = seen
            lastWatchedDays = try service.db.lastWatchedDays()
            reviews = Dictionary(try service.db.phoneReviews().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            onServices = try service.db.titlesOnServices(myServices)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func title(_ id: String) -> Title? { titles.first { $0.id == id } }

    // icloud

    private func startSync(_ s: WatchlistService) {
        guard cloud == nil else { return }
        let sync = CloudSync(db: s.db, paths: s.paths, today: { DateText.day(Date()) })
        sync.onStatus = { status in
            Task { @MainActor in PhoneModel.shared.syncStatus = status }
        }
        sync.onTMDBKey = { key in
            Task { @MainActor in await PhoneModel.shared.keyArrived(key) }
        }
        sync.onStreamingSettings = { config in
            Task { @MainActor in await PhoneModel.shared.streamingSettingsArrived(config) }
        }
        sync.onRemoteChange = { added in
            Task { @MainActor in await PhoneModel.shared.applyRemote(added) }
        }
        cloud = sync
        sync.start()
    }

    private func useConfig(_ c: AppConfig) {
        myServices = c.myServices
        region = c.region
        includeRentBuy = c.includeRentBuy
    }

    /// services or country changed on the mac: look the titles up on them now, so the streaming
    /// lists fill in without waiting for the next check
    private func streamingSettingsArrived(_ c: AppConfig) async {
        service?.config = c
        useConfig(c)
        reload()
        await check(force: true)
    }

    /// what arrived in the last 30 days, from the cached season lists and streaming checks
    func loadRecent() async {
        guard let service, service.client != nil else { return }
        if let r = try? await service.recentActivity(days: 30) { recent = r }
    }

    func providers(_ t: Title) async -> ProviderInfo? {
        guard let service, service.client != nil else { return nil }
        return try? await service.providers(t)
    }

    private func applyRemote(_ added: [Title]) async {
        reload()
        guard let service, service.client != nil, !added.isEmpty else { return }
        for t in added { _ = try? await service.refresh(t) }
        reload()
    }

    /// when the app comes back to the front: pick up other devices' changes, and refresh tmdb details now and then
    func becameActive() async {
        await cloud?.fetchNow()
        // the mac may have missed a review it has not answered in ten minutes
        try? service?.db.requeueWaitingReviews(sentBefore: Date().addingTimeInterval(-600))
        cloud?.pushLocalChanges()
        if let last = lastChecked, Date().timeIntervalSince(last) < 3 * 3600 {
            await loadRecent()
            return
        }
        await check()
    }

    // status, the same rules as the mac app

    func isFinished(_ t: Title) -> Bool {
        switch t.mediaType {
        case .movie:
            return t.watchedOn != nil
        case .tv:
            let ended = ["Ended", "Canceled", "Cancelled"].contains(t.status ?? "")
                || t.seriesType?.caseInsensitiveCompare("Miniseries") == .orderedSame
            return ended && (unwatched[t.id] ?? 0) == 0 && !(watched[t.id] ?? []).isEmpty
        }
    }

    func canWatchNow(_ t: Title) -> Bool {
        switch t.mediaType {
        case .tv:
            return (unwatched[t.id] ?? 0) > 0
        case .movie:
            let released = [t.regionReleaseDate, t.digitalReleaseDate].compactMap { $0 }.contains { $0 <= today }
            return t.watchedOn == nil && released
        }
    }

    func status(_ t: Title) -> PhoneStatus {
        if t.isStopped { return .stopped }
        if isFinished(t) { return .watched }
        return canWatchNow(t) ? .toWatch : .waiting
    }

    // lists

    /// shows with unwatched episodes and one aired in the last 30 days, the most recently aired first.
    /// older ones stay in To Watch.
    var newEpisodes: [Title] {
        let start = DateText.addDays(today, -30)
        return titles.filter { !$0.isStopped && (unwatched[$0.id] ?? 0) > 0 && ($0.lastAiredDate ?? "") >= start }
            .sorted { ($0.lastAiredDate ?? "") > ($1.lastAiredDate ?? "") }
    }

    /// next episodes and movie releases in the next 30 days
    var upcoming: [(title: Title, date: String)] {
        let limit = DateText.addDays(today, 30)
        return titles.filter { !$0.isStopped }
            .compactMap { t in t.nextDate(today: today).flatMap { $0 <= limit ? (t, $0) : nil } }
            .sorted { $0.date < $1.date }
    }

    /// shows with unwatched episodes, then released movies you have not seen
    var toWatch: [Title] {
        titles.filter { !$0.isStopped && !isFinished($0) && canWatchNow($0) }.sorted { a, b in
            if (a.mediaType == .tv) != (b.mediaType == .tv) { return a.mediaType == .tv }
            let ua = unwatched[a.id] ?? 0, ub = unwatched[b.id] ?? 0
            return ua == ub ? a.title.localizedStandardCompare(b.title) == .orderedAscending : ua > ub
        }
    }

    func library(_ status: PhoneStatus, type: MediaType?, search: String, sort: LibrarySort, reversed: Bool) -> [Title] {
        let items = titles.filter { t in
            (status == .all || self.status(t) == status)
                && (type == nil || t.mediaType == type)
                && (search.isEmpty || t.title.localizedCaseInsensitiveContains(search))
        }
        return LibrarySort.sorted(items, reversed: reversed, name: \.title,
                                  key: sort == .title ? nil : { self.sortDate($0, sort) })
    }

    /// the date a library sort goes by, nil when the title has none
    func sortDate(_ t: Title, _ sort: LibrarySort) -> String? {
        switch sort {
        case .watched: return t.mediaType == .movie ? t.watchedOn : lastWatchedDays[t.id]
        case .added: return t.addedOn.isEmpty ? nil : t.addedOn
        case .released: return t.latestRelease(today: today)
        default: return nil
        }
    }

    // actions

    func run(_ body: () throws -> Void) {
        do { try body() } catch { errorMessage = error.localizedDescription }
        reload()
    }

    func runAsync(_ body: () async throws -> Void) async {
        do { try await body() } catch { errorMessage = error.localizedDescription }
        reload()
    }

    func check(force: Bool = false) async {
        guard let service, service.client != nil, !checking else { return }
        checking = true
        defer { checking = false }
        await runAsync { _ = try await service.check(force: force) }
        lastChecked = Date()
        await loadRecent()
    }

    func search(_ text: String) async -> [SearchResult] {
        guard let service, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        do {
            return try await service.search(text).filter { $0.kind != nil }
        } catch {
            // typing another letter cancels the search in flight, which is not a failure
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return [] }
            errorMessage = error.localizedDescription
            return []
        }
    }

    /// details for a search result that is not on the watchlist yet, for its preview page. nil when tmdb
    /// cannot be reached; the page then shows what the search result itself carries.
    func preview(_ r: SearchResult) async -> TitlePreview? {
        guard let client = service?.client, let kind = r.kind else { return nil }
        do {
            switch kind {
            case .movie:
                let m = try await client.movie(r.id)
                var p = TitlePreview(status: m.status, overview: m.overview, genres: m.genres?.map(\.name) ?? [])
                if let d = DateText.normalize(m.releaseDate) { p.facts.append(.init(label: "Release", value: Dates.short(d))) }
                return p
            case .tv:
                let t = try await client.tv(r.id)
                var p = TitlePreview(status: t.status, overview: t.overview)
                if let n = t.numberOfSeasons, n > 0 { p.facts.append(.init(label: "Seasons", value: "\(n)")) }
                if let last = t.lastEpisodeToAir, let d = DateText.normalize(last.airDate) {
                    let code = EpisodeRef(season: last.seasonNumber, episode: last.episodeNumber).code
                    p.facts.append(.init(label: "Last episode", value: "\(code) · \(Dates.short(d))"))
                }
                if let next = t.nextEpisodeToAir, let d = DateText.normalize(next.airDate) {
                    let code = EpisodeRef(season: next.seasonNumber, episode: next.episodeNumber).code
                    p.facts.append(.init(label: "Next episode", value: "\(code) · \(Dates.short(d))"))
                }
                return p
            }
        } catch {
            return nil
        }
    }

    func isTracked(_ r: SearchResult) -> Bool {
        guard let kind = r.kind else { return false }
        return titles.contains { $0.tmdbId == r.id && $0.mediaType == kind }
    }

    func add(_ r: SearchResult, caughtUp: Bool) async {
        guard let service else { return }
        await runAsync { _ = try await service.add(r, caughtUp: caughtUp) }
    }

    func remove(_ t: Title) {
        guard let service else { return }
        run { _ = try service.remove(t.tmdbId, t.mediaType) }
    }

    func setEpisode(_ t: Title, _ ep: EpisodeRef, watched on: Bool) {
        guard let service else { return }
        run { try service.setWatched(t.tmdbId, season: ep.season, episode: ep.episode, watched: on) }
    }

    func setSeason(_ t: Title, _ eps: [EpisodeRef], watched on: Bool) {
        guard let service else { return }
        run { try service.db.setWatched(tmdbId: t.tmdbId, eps, watched: on, on: today) }
    }

    func markUpTo(_ t: Title, _ ep: EpisodeRef) async {
        guard let service else { return }
        await runAsync { _ = try await service.markAllUpTo(t.tmdbId, season: ep.season, episode: ep.episode) }
    }

    func setMovieWatched(_ t: Title, _ on: Bool) {
        guard let service else { return }
        run { try service.setMovieWatched(t, on: on ? today : nil) }
    }

    // reviews

    func savedReview(_ t: Title, season: Int) -> PhoneReview? {
        reviews["\(t.id)-\(t.mediaType == .movie ? 0 : season)"]
    }

    func review(for t: Title, season: Int) -> PhoneReview? {
        do { return try service?.phoneReview(for: t, season: season) } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func saveDraft(_ r: PhoneReview) {
        guard let service else { return }
        run { try service.savePhoneDraft(r) }
    }

    /// puts a review back as it was before editing, or removes it when there was none
    func restoreReview(_ r: PhoneReview, to original: PhoneReview?) {
        guard let service else { return }
        run {
            if let original { try service.db.upsertPhoneReview(original) } else { try service.db.deletePhoneReview(r) }
        }
    }

    func deleteReview(_ r: PhoneReview) {
        guard let service else { return }
        run { try service.db.deletePhoneReview(r) }
    }

    /// hands the review to the mac. reviewing a movie means you watched it.
    func sendReview(_ r: PhoneReview, replace: Bool) {
        guard let service else { return }
        run {
            try service.sendPhoneReview(r, replace: replace)
            if let t = title("\(r.mediaType.rawValue)-\(r.tmdbId)"), t.mediaType == .movie, t.watchedOn == nil {
                try service.setMovieWatched(t, on: r.finishedOn ?? today)
            }
        }
    }

    func setStopped(_ t: Title, _ on: Bool) async {
        guard let service else { return }
        await runAsync { _ = try await service.setStopped(t.tmdbId, t.mediaType, stopped: on) }
    }

    func setAllAvailable(_ t: Title, _ on: Bool) {
        guard let service else { return }
        run { try service.setAllAvailable(t, on) }
    }

    func episodes(_ t: Title, season: Int) async -> [EpisodeDetail] {
        guard let service else { return [] }
        do { return try await service.episodes(t, season: season) } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    func seasons(_ t: Title) -> [SeasonSummary] {
        (try? service?.db.seasons(tmdbId: t.tmdbId)) ?? []
    }

    /// the key came from another device through icloud: start using it and fill in details
    func keyArrived(_ key: String) async {
        guard let service else { return }
        service.client = TMDBClient(apiKey: key, db: service.db)
        hasKey = true
        await check()
    }

    func saveKey(_ key: String) async {
        guard let service else { return }
        do {
            try APIKeyStore.save(key, service.paths)
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            service.client = trimmed.isEmpty ? nil : TMDBClient(apiKey: trimmed, db: service.db)
            hasKey = service.client != nil
            cloud?.pushTMDBKey()
            if hasKey { await check() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
