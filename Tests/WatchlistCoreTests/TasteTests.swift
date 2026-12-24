import Foundation
import Testing
@testable import WatchlistCore

@Suite struct TasteTests {
    func title(_ id: Int, _ rating: Double, genres: [String] = [], themes: [String] = [], type: MediaType = .movie) -> TaggedTitle {
        TaggedTitle(tmdbId: id, mediaType: type, name: "T\(id)", rating: rating, reviewCount: 1, reviewID: "r\(id)",
                    tags: NoteTags(genres: genres, themes: themes))
    }

    @Test func aLongRecordOutranksOneHighRating() {
        var titles = (1...10).map { title($0, 4.5, themes: ["Satire"]) }
        titles.append(title(11, 5, themes: ["Physics"]))
        titles += (12...30).map { title($0, 2.5, themes: ["Heist"]) }
        let scores = Taste(titles: titles).scores(.theme)
        #expect(scores.map(\.name) == ["Satire", "Physics", "Heist"])
        #expect(scores.map(\.tooFew) == [false, true, false])
        #expect(scores[1].average == 5)
        #expect(scores[0].count == 10)
    }

    @Test func filtersByTypeAndCombinesTagsIgnoringCase() {
        let taste = Taste(titles: [title(1, 4, genres: ["Crime"], themes: ["Heist"]), title(2, 2, genres: ["Crime"]),
                                   title(3, 5, genres: ["Crime"], themes: ["Heist"], type: .tv)])
        #expect(taste.titles(genres: ["crime"], themes: ["HEIST"]).map(\.tmdbId) == [3, 1])
        #expect(taste.only(.movie).average == 3)
        #expect(taste.tagged(.theme) == 2)
        #expect(Taste().scores(.genre).isEmpty && Taste().average == 0)
    }

    @Test func readsShowNotesOnceAndUnsentChoices() throws {
        let t = TagTests()
        let root = try t.vault([
            "Index/Silo.md": "---\ntype: Television\ngenre:\n  - \"[[Science Fiction]]\"\nthemes:\n  - \"[[Dystopia]]\"\n---\n# Silo\n",
            "TV/Silo - Season 1.md": "---\nrating: 5\nwatchlist_id: tv-7-1\n---\n",
            "Moved/A.md": "---\ngenre:\n  - \"[[Horror]]\"\nwatchlist_id: movie-1-0\n---\n",
        ])
        let s = try t.service()
        for (season, rating) in [(1, 5.0), (2, 4.0)] {
            try s.saveReview(Review(tmdbId: 7, mediaType: .tv, season: season, noteTitle: "Silo - Season \(season)", rating: rating, connectedTo: "Silo"))
        }
        var a = Review(tmdbId: 1, mediaType: .movie, noteTitle: "A", rating: 3, exportPath: "Film/A.md")
        a.tagEdits = TagEdits(base: NoteTags(genres: ["Horror"]), mine: NoteTags(genres: ["Horror"], themes: ["Heist"]))
        try s.saveReview(a)
        try s.saveReview(Review(tmdbId: 2, mediaType: .movie, noteTitle: "Unrated"))

        let taste = try s.taste(vault: root)
        #expect(taste.titles.count == 2)
        let show = try #require(taste.titles.first { $0.mediaType == .tv })
        #expect(show.name == "Silo" && show.rating == 4.5 && show.reviewCount == 2 && show.reviewID == "tv-7-2")
        #expect(show.tags == NoteTags(genres: ["Science Fiction"], themes: ["Dystopia"]))
        #expect(taste.titles.first { $0.mediaType == .movie }?.tags == NoteTags(genres: ["Horror"], themes: ["Heist"]))
    }

    @Test func promptHasTagsAndRankings() {
        let reviews = (1...3).map { Review(tmdbId: $0, mediaType: .movie, noteTitle: "T\($0)", rating: 4) }
        let taste = Taste(titles: (1...3).map { title($0, 4, genres: ["Crime"], themes: $0 == 1 ? ["Heist"] : []) })
        let prompt = TasteProfile.systemPrompt(reviews: reviews, watchlist: [], services: [], region: "US", today: "2026-12-24", taste: taste)
        #expect(prompt.contains("4/5 T1 (movie) genres: Crime; themes: Heist\n"))
        #expect(prompt.contains("Genres ranked (3 of 3 titles have one):\n- Crime: average 4.00, 3 titles\n"))
        #expect(prompt.contains("Too few titles to rank: Heist (1, average 4.00)"))
    }
}
