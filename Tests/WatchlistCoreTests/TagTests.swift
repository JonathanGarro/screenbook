import Foundation
import Testing
@testable import WatchlistCore

@Suite struct TagTests {
    func vault(_ notes: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID().uuidString)")
        var all = ["Index/Heist.md": "---\ntype: Theme\n---\n# Heist\n", "Index/Time Travel.md": "---\ntype: Theme\n---\n# Time Travel\n",
                   "Index/Horror.md": "---\ntype: Genre\n---\n# Horror\n", "Philosophy/Western.md": "# Western\n"]
        all.merge(notes) { _, new in new }
        for (path, text) in all {
            let u = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }
        return root
    }

    func read(_ root: URL, _ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func service(_ mock: MockTransport = MockTransport(), index: String = "Index") throws -> WatchlistService {
        var c = AppConfig()
        c.obsidianFilmFolder = "Film"; c.obsidianTVFolder = "TV"; c.obsidianIndexFolder = index
        return try makeService(mock, Clock("2026-02-01"), config: c)
    }

    @Test func readsEveryListStyle() {
        let text = "---\ngenre:\n  - \"[[Science Fiction]]\"\n  - '[[Hubs/It''s Odd|odd]]'\nthemes: [\"[[Heist]]\", Satire]\n---\n# X\n"
        #expect(ObsidianNote.tags(in: text) == NoteTags(genres: ["Science Fiction", "It's Odd"], themes: ["Heist", "Satire"]))
        #expect(ObsidianNote.tags(in: "---\ngenre: \"[[Horror]]\"\nthemes:\n---\n") == NoteTags(genres: ["Horror"]))
        #expect(ObsidianNote.tags(in: "no properties") == NoteTags())
    }

    @Test func writesBeforeTheIdAndKeepsExistingItems() {
        let text = "---\ntype: Film\ngenre:\n  - '[[Hubs/Horror|scary]]'\nwatchlist_id: movie-1-0\n---\n# X\n\nBody.\n"
        let out = ObsidianNote.setTags(text, NoteTags(genres: ["Horror", "Comedy"], themes: ["Heist"]))
        #expect(out == "---\ntype: Film\ngenre:\n  - '[[Hubs/Horror|scary]]'\n  - \"[[Comedy]]\"\nthemes:\n  - \"[[Heist]]\"\nwatchlist_id: movie-1-0\n---\n# X\n\nBody.\n")
        #expect(ObsidianNote.setTags(out, ObsidianNote.tags(in: out)) == out)
        #expect(ObsidianNote.setTags(text, NoteTags()) == "---\ntype: Film\nwatchlist_id: movie-1-0\n---\n# X\n\nBody.\n")
    }

    @Test func editsKeepWhatObsidianChanged() {
        let e = TagEdits(base: NoteTags(genres: ["Horror", "Comedy"]), mine: NoteTags(genres: ["Horror", "Crime"], themes: ["Heist"]))
        #expect(e.applied(to: NoteTags(genres: ["Horror", "Comedy", "War"], themes: ["Satire"]))
                == NoteTags(genres: ["Horror", "War", "Crime"], themes: ["Satire", "Heist"]))
    }

    @Test func suggestionsUseVaultNames() {
        let s = TagSuggestions.make(genres: ["Drama", "Western", "Sci-Fi & Fantasy"], keywords: ["time loop", "bank heist", "spy"],
                                    themes: ["Heist", "Time Travel"])
        #expect(s.genres == ["Westerns"])
        #expect(s.choices.map(\.options) == [["Science Fiction", "Fantasy"]])
        #expect(s.themes == ["Heist", "Time Travel"])
    }

    @Test func tmdbGenresAndKeywordsForBothKinds() async throws {
        let mock = MockTransport()
        mock.on("movie/1", #"{"id":1,"title":"A","genres":[{"id":27,"name":"Horror"}]}"#)
        mock.on("movie/1/keywords", #"{"id":1,"keywords":[{"id":9,"name":"heist"}]}"#)
        mock.on("tv/2", #"{"id":2,"name":"B","genres":[{"id":80,"name":"Crime"}]}"#)
        mock.on("tv/2/keywords", #"{"id":2,"results":[{"id":9,"name":"time travel"}]}"#)
        let s = try service(mock)
        let film = try await s.tagSuggestions(for: Review(tmdbId: 1, mediaType: .movie, noteTitle: "A"), themes: ["Heist", "Time Travel"])
        #expect(film.genres == ["Horror"] && film.themes == ["Heist"])
        let show = try await s.tagSuggestions(for: Review(tmdbId: 2, mediaType: .tv, season: 1, noteTitle: "B"), themes: ["Heist", "Time Travel"])
        #expect(show.genres == ["Crime"] && show.themes == ["Time Travel"])
    }

    @Test func movieTagsGoOnTheNoteAndNewHubsAreCreated() async throws {
        let root = try vault(), s = try service()
        var r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "A", rating: 4, body: "Good.")
        r.tagEdits = TagEdits(base: NoteTags(), mine: NoteTags(genres: ["Horror"], themes: ["Cults"]))
        try s.saveReview(r)
        #expect(try s.reviews().first?.tagEdits == r.tagEdits)
        let sent = try await s.sendReview(r, vault: root).review
        #expect(sent.tagEdits == nil)
        let text = try read(root, "Film/A.md")
        #expect(text.contains("genre:\n  - \"[[Horror]]\"\nthemes:\n  - \"[[Cults]]\"\nwatchlist_id: movie-1-0\n---"))
        #expect(try read(root, "Index/Cults.md") == "---\ntype: Theme\n---\n# Cults\n")
        #expect(try read(root, "Index/Horror.md") == "---\ntype: Genre\n---\n# Horror\n")
        // sending again without changes keeps them, in place
        _ = try await s.sendReview(sent, overwrite: true, vault: root)
        #expect(try read(root, "Film/A.md") == text)
        #expect(try s.knownTags(vault: root) == NoteTags(genres: ["Horror"], themes: ["Cults", "Heist", "Time Travel"]))
    }

    @Test func newHubsStartWithTheTextOthersShare() async throws {
        let table = "![[Titles.base]]"
        let root = try vault(["Index/Heist.md": "---\ntype: Theme\n---\n# Heist\n\n\(table)\n",
                              "Index/Time Travel.md": "---\ntype: Theme\n---\n# Time Travel\n\n\(table)\n",
                              "Index/Satire.md": "---\ntype: Theme\n---\n# Satire\n\nMy own notes.\n",
                              "Index/Horror.md": "---\ntype: Genre\n---\n# Horror\n\nOnly here.\n"]), s = try service()
        var r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "A")
        r.tagEdits = TagEdits(base: NoteTags(), mine: NoteTags(genres: ["Noir"], themes: ["Cults"]))
        _ = try await s.sendReview(r, vault: root)
        #expect(try read(root, "Index/Cults.md") == "---\ntype: Theme\n---\n# Cults\n\n\(table)\n")
        // one hub's own text is not shared text
        #expect(try read(root, "Index/Noir.md") == "---\ntype: Genre\n---\n# Noir\n")
    }

    @Test func showTagsGoOnTheIndexNote() async throws {
        let root = try vault(["Index/Silo.md": "---\ntype: Television\nthemes:\n  - \"[[Heist]]\"\n---\n# Silo\n\nMine.\n"]), s = try service()
        var r = Review(tmdbId: 2, mediaType: .tv, season: 2, noteTitle: "Silo - Season 2", connectedTo: "Index/Silo|Silo")
        let context = try #require(try s.tagContext(for: r, vault: root))
        #expect(context.onShowNote && context.current == NoteTags(themes: ["Heist"]))
        r.tagEdits = TagEdits(base: context.current, mine: NoteTags(genres: ["Horror"], themes: ["Heist"]))
        _ = try await s.sendReview(r, vault: root)
        #expect(try read(root, "Index/Silo.md") == "---\ntype: Television\nthemes:\n  - \"[[Heist]]\"\ngenre:\n  - \"[[Horror]]\"\n---\n# Silo\n\nMine.\n")
        #expect(try !read(root, "TV/Silo - Season 2.md").contains("genre:"))
    }

    @Test func franchiseSeriesKeepTheirOwnTags() async throws {
        let marvel = "---\ntype: Film\n---\n# Marvel\n"
        let root = try vault(["Index/Marvel.md": marvel]), s = try service()
        var r = Review(tmdbId: 3, mediaType: .tv, season: 1, noteTitle: "WandaVision", connectedTo: "Marvel")
        r.tagEdits = TagEdits(base: NoteTags(), mine: NoteTags(genres: ["Horror"]))
        _ = try await s.sendReview(r, vault: root)
        #expect(try read(root, "TV/WandaVision.md").contains("genre:\n  - \"[[Horror]]\""))
        #expect(try read(root, "Index/Marvel.md") == marvel)
    }

    @Test func offWithoutAnIndexFolder() async throws {
        let root = try vault(), s = try service(index: "")
        var r = Review(tmdbId: 1, mediaType: .movie, noteTitle: "A")
        #expect(try s.tagContext(for: r, vault: root) == nil)
        r.tagEdits = TagEdits(base: NoteTags(), mine: NoteTags(genres: ["Horror"]))
        _ = try await s.sendReview(r, vault: root)
        #expect(try !read(root, "Film/A.md").contains("genre"))
    }

    @Test func newNamesMustBeFree() throws {
        let root = try vault(), s = try service()
        #expect(try s.newTagProblem("Cults", vault: root) == nil)
        #expect(try s.newTagProblem("western", vault: root)?.contains("Philosophy/Western.md") == true)
        #expect(try s.newTagProblem("A/B", vault: root) != nil)
    }

    @Test func unsentTagsSurviveASync() async throws {
        let root = try vault(), s = try service()
        var r = try await s.sendReview(Review(tmdbId: 1, mediaType: .movie, noteTitle: "A", body: "Good."), vault: root).review
        r.tagEdits = TagEdits(base: NoteTags(), mine: NoteTags(themes: ["Heist"]))
        try s.saveReview(r, markEdited: true)
        _ = try s.syncReviewsFromObsidian(vault: root)
        let kept = try #require(try s.reviews().first)
        #expect(kept.tagEdits == r.tagEdits && kept.localEdits)
        // choosing obsidian's version drops them
        #expect(try s.syncReview(kept, force: true, vault: root).review.tagEdits == nil)
        #expect(try s.reviews().first?.tagEdits == nil)
    }
}
