import Foundation

// what your ratings say about genres and themes. insights, ask claude, and the cli all read this.

public enum TagKind: String, CaseIterable, Identifiable, Sendable {
    case genre
    case theme

    public var id: String { rawValue }
    public var label: String { self == .genre ? "Genre" : "Theme" }
    public var plural: String { self == .genre ? "Genres" : "Themes" }
}

/// a movie or show you rated, with its genres and themes. a show counts once, at the average of its seasons.
public struct TaggedTitle: Identifiable, Hashable, Sendable {
    public var tmdbId: Int
    public var mediaType: MediaType
    public var name: String
    /// out of 5
    public var rating: Double
    /// how many reviews the rating averages: 1 for a movie, the rated seasons for a show
    public var reviewCount: Int
    /// the latest review, for opening it
    public var reviewID: String
    public var tags: NoteTags

    public var id: String { "\(mediaType.rawValue)-\(tmdbId)" }

    public func names(_ kind: TagKind) -> [String] { kind == .genre ? tags.genres : tags.themes }
}

/// how you rate the titles with one genre or theme
public struct TagScore: Identifiable, Hashable, Sendable {
    public var kind: TagKind
    public var name: String
    public var count: Int
    /// the plain average, out of 5
    public var average: Double
    /// the average pulled toward your overall one, more so with fewer titles. this is what ranks.
    public var score: Double
    /// too few titles to say much, so it is listed apart from the ranking
    public var tooFew: Bool { count < Taste.minimumTitles }

    public var id: String { "\(kind.rawValue)-\(name.lowercased())" }
}

public struct Taste: Hashable, Sendable {
    /// a tag needs this many titles to be ranked
    public static let minimumTitles = 3
    /// how many titles at your overall average each tag starts with, so a few high ratings do not outrank a long record
    static let priorTitles = 5.0

    public var titles: [TaggedTitle]

    public init(titles: [TaggedTitle] = []) { self.titles = titles }

    /// your average across every rated title, tagged or not
    public var average: Double {
        titles.isEmpty ? 0 : titles.map(\.rating).reduce(0, +) / Double(titles.count)
    }

    public func only(_ type: MediaType?) -> Taste {
        type.map { t in Taste(titles: titles.filter { $0.mediaType == t }) } ?? self
    }

    /// how many titles have at least one tag of this kind
    public func tagged(_ kind: TagKind) -> Int { titles.filter { !$0.names(kind).isEmpty }.count }

    /// every genre or theme, the ones you like most first
    public func scores(_ kind: TagKind) -> [TagScore] {
        let overall = average
        var groups: [String: (name: String, ratings: [Double])] = [:]
        for t in titles {
            var seen = Set<String>()
            for name in t.names(kind) where seen.insert(name.lowercased()).inserted {
                groups[name.lowercased(), default: (name, [])].ratings.append(t.rating)
            }
        }
        return groups.values.map { g in
            let n = Double(g.ratings.count), sum = g.ratings.reduce(0, +)
            return TagScore(kind: kind, name: g.name, count: g.ratings.count, average: sum / n,
                            score: (sum + Self.priorTitles * overall) / (n + Self.priorTitles))
        }.sorted {
            $0.score == $1.score ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.score > $1.score
        }
    }

    /// titles that have every one of these genres and themes, highest rated first
    public func titles(genres: [String] = [], themes: [String] = []) -> [TaggedTitle] {
        titles.filter { t in genres.allSatisfy(t.tags.genres.containsTag) && themes.allSatisfy(t.tags.themes.containsTag) }
            .sorted { $0.rating == $1.rating ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.rating > $1.rating }
    }
}

extension WatchlistService {
    /// your rated titles with the genres and themes their notes have, including choices not sent to obsidian yet.
    /// ratings are screenbook's own, so without an index folder or a vault the titles just have no tags.
    public func taste(vault explicit: URL? = nil) throws -> Taste {
        let rated = try db.allReviews().filter { ($0.rating ?? 0) > 0 }
        let vault = tagsEnabled ? try? vaultURL(explicit) : nil
        let index = try vault.map { try noteIndex(vault: $0) } ?? [:]
        var showTags: [URL: NoteTags] = [:]

        func tags(_ r: Review) -> NoteTags {
            guard let vault else { return NoteTags() }
            var url = showNote(for: r, vault: vault)
            if url == nil, let path = index[r.id] ?? r.exportPath { url = vault.appendingPathComponent(path) }
            var current = NoteTags()
            if let url {
                if let known = showTags[url] {
                    current = known
                } else {
                    current = (try? String(contentsOf: url, encoding: .utf8)).map(ObsidianNote.tags(in:)) ?? NoteTags()
                    showTags[url] = current
                }
            }
            return r.tagEdits?.applied(to: current) ?? current
        }

        let groups = Dictionary(grouping: rated) { "\($0.mediaType.rawValue)-\($0.tmdbId)" }
        return Taste(titles: groups.values.map { group in
            let seasons = group.sorted { $0.season < $1.season }
            let last = seasons[seasons.count - 1]
            var all = NoteTags()
            for t in seasons.map(tags) {
                for g in t.genres where !all.genres.containsTag(g) { all.genres.append(g) }
                for th in t.themes where !all.themes.containsTag(th) { all.themes.append(th) }
            }
            return TaggedTitle(tmdbId: last.tmdbId, mediaType: last.mediaType,
                               name: last.mediaType == .tv ? NoteImport.splitSeason(last.noteTitle).show : last.noteTitle,
                               rating: seasons.compactMap(\.rating).reduce(0, +) / Double(seasons.count),
                               reviewCount: seasons.count, reviewID: last.id, tags: all)
        }.sorted { $0.id < $1.id })
    }
}
