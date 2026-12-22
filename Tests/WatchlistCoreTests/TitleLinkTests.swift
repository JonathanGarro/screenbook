import Foundation
import Testing
@testable import WatchlistCore

@Suite struct TitleLinkTests {
    let titles = ["Dune", "It", "Us", "Star Wars", "Inside Out", "Inside Out 2", "Cloverfield", "Westworld", "Schitt's Creek"].map { TitleTarget(name: $0) }

    func names(_ text: String, excluding: [String] = []) -> [String] {
        TitleLinks.find(in: text, targets: titles, excluding: excluding).map(\.target.name)
    }

    @Test func linksTheFirstMentionAndKeepsTheWords() throws {
        let text = "More fun than *Star Wars*. Star Wars again."
        let s = TitleLinks.find(in: text, targets: titles)
        #expect(s.count == 1)
        #expect(TitleLinks.apply(s[0], to: text) == "More fun than *[[Star Wars]]*. Star Wars again.")
        #expect(TitleLinks.apply(s[0], to: "changed") == nil)
    }

    @Test func oneWordTitlesNeedAReasonToMatch() {
        #expect(names("It was fine. Give Us a break, and Us too.") == [])
        #expect(names("Some *It*, some _Us_, some “Dune”") == ["It", "Us", "Dune"])
        #expect(names("I kept thinking about Westworld and HBO's Dune.") == ["Westworld", "Dune"])
        #expect(names("Dune opens slowly. It reminded me of 10 Cloverfield Lane. Evan Westworld was good.") == [])
    }

    @Test func longestTitleWins() {
        #expect(names("Better than Inside Out 2 by far") == ["Inside Out 2"])
    }

    @Test func skipsLinksHeadingsAndTheReviewItself() {
        #expect(names("# Star Wars\n[[Films/Westworld|that show]] and Westworld, [Inside Out](https://x.com)") == [])
        #expect(names("I love Star Wars", excluding: ["star wars"]) == [])
        #expect(names("I love Schitt's Creek", excluding: ["Schitt’s Creek"]) == [])
    }

    @Test func curlyApostrophesMatchAndStay() {
        let s = TitleLinks.find(in: "Like Schitt’s Creek", targets: titles)
        #expect(s.map(\.markup) == ["[[Schitt's Creek|Schitt’s Creek]]"])
    }

    @Test func readsTargetsFromTheVault() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in ["Index/Heist.md": "---\ntype: Theme\n---\n", "Index/Silo.md": "# Silo\n", "Film/Dune - Part One.md": "# x\n",
                             "Film/Superman (2025).md": "# x\n", "Film/Fox.md": "# x\n", "Animals/Fox.md": "# x\n",
                             "TV/Silo - Season 1.md": "# x\n", "TV/Homecoming - Season 2.md": "# x\n", "TV/Homecoming - Season 1.md": "# x\n"] {
            let u = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }
        var c = AppConfig()
        c.obsidianFilmFolder = "Film"; c.obsidianTVFolder = "TV"; c.obsidianIndexFolder = "Index"
        let targets = try makeService(MockTransport(), Clock("2026-02-01"), config: c).titleTargets(vault: root)
        func link(_ text: String) -> [String] { TitleLinks.find(in: text, targets: targets).map(\.markup) }
        #expect(!targets.contains { $0.name == "Heist" })
        #expect(link("See Dune: Part One") == ["[[Dune - Part One|Dune: Part One]]"])
        #expect(link("the new *Superman*") == ["[[Superman (2025)|Superman]]"])
        #expect(link("the *Fox*") == ["[[Film/Fox|Fox]]"])
        #expect(link("both *Silo* and *Homecoming*") == ["[[Silo]]", "[[Homecoming - Season 1|Homecoming]]"])
    }

    @Test func aReviewDoesNotLinkToItsOwnShow() {
        let r = Review(tmdbId: 1, mediaType: .tv, season: 2, noteTitle: "Silo - Season 2", connectedTo: "[[Silo]]")
        #expect(WatchlistService.ownTitles(r).contains("Silo"))
    }
}
