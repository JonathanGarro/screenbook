import Foundation
import Testing
@testable import WatchlistCore

// reviews written on the iphone, and library order

@Suite("phone reviews")
struct PhoneReviewTests {
    let vault: URL
    let clock = Clock("2026-03-10")

    init() throws {
        vault = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    }

    func device() async throws -> WatchlistService {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        let s = try makeService(mock, clock)
        _ = try await s.add(SearchResult(id: 100, mediaType: "movie"))
        return s
    }

    /// carries one side's outbox to the other, like icloud
    func sync(_ from: WatchlistService, _ to: WatchlistService) throws {
        for e in try from.db.outbox() {
            if case .review(let id, let type, let s)? = SyncName.parse(e.recordName) {
                if e.isDelete {
                    try to.db.applyRemote([.deleted(e.recordName)], today: "2026-03-10")
                } else if let r = try from.db.phoneReview(id, type, s) {
                    try to.db.applyRemote([.review(r)], today: "2026-03-10")
                }
            }
            try from.db.clearOutbox(e.recordName)
        }
    }

    func write(_ s: WatchlistService, _ body: String, rating: Double = 4, replace: Bool = false) throws {
        var r = try s.phoneReview(for: try s.resolve(100, .movie))
        r.body = body
        r.rating = rating
        try s.sendPhoneReview(r, replace: replace)
    }

    func state(_ s: WatchlistService) throws -> PhoneReview.State? { try s.db.phoneReview(100, .movie, 0)?.state }
    func note() throws -> String {
        try String(contentsOf: vault.appendingPathComponent("Film/Test Movie.md"), encoding: .utf8)
    }

    @Test func reachesTheVaultAndIsAnswered() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Loved it.", rating: 4.5)
        #expect(try state(phone) == .waiting)
        try sync(phone, mac)
        #expect(try await mac.deliverPhoneReviews(vault: vault))
        #expect(try note().contains("rating: 4.5"))
        #expect(try note().contains("Loved it."))
        #expect(try mac.resolve(100, .movie).watchedOn == "2026-03-10")
        try sync(mac, phone)
        #expect(try state(phone) == .sent)
        // nothing left to do or send
        #expect(try await !mac.deliverPhoneReviews(vault: vault))
        #expect(try phone.db.outbox().filter { $0.recordName.hasPrefix("review") }.isEmpty)
    }

    @Test func editsFromThePhoneUpdateTheNote() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "First.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        // sent again before the answer came back
        try write(phone, "Second.")
        try sync(mac, phone)
        #expect(try state(phone) == .waiting)
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try note().contains("Second."))
        #expect(try !note().contains("First."))
    }

    @Test func aDifferentReviewIsOnlyReplacedWhenAsked() async throws {
        let phone = try await device(), mac = try await device()
        var mine = try mac.review(for: try mac.resolve(100, .movie))
        mine.body = "Written on the mac."
        _ = try await mac.sendReview(mine, vault: vault)
        try write(phone, "Written on the phone.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try note().contains("Written on the mac."))
        try sync(mac, phone)
        #expect(try state(phone) == .exists)

        try write(phone, "Written on the phone.", replace: true)
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try note().contains("Written on the phone."))
        #expect(try state(mac) == .sent)
    }

    @Test func editsInObsidianAreNotOverwritten() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "First.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        let url = vault.appendingPathComponent("Film/Test Movie.md")
        try note().replacingOccurrences(of: "First.", with: "Reworked in Obsidian.").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        try write(phone, "Second.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try note().contains("Reworked in Obsidian."))
        #expect(try state(mac) == .exists)
    }

    @Test func aMissingVaultIsRetried() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Loved it.")
        try sync(phone, mac)
        let gone = URL(fileURLWithPath: "/nonexistent/vault")
        #expect(try await mac.deliverPhoneReviews(vault: gone))
        #expect(try state(mac) == .failed)
        // the same failure is not sent over and over
        #expect(try await !mac.deliverPhoneReviews(vault: gone))
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try state(mac) == .sent)
    }

    @Test func resendingAnAnsweredReviewBringsTheAnswerBack() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Loved it.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        // the answer got lost, and the phone asks again
        try mac.db.clearOutbox("review-movie-100-0")
        try phone.db.requeueWaitingReviews(sentBefore: Date())
        #expect(try phone.db.outboxEntry("review-movie-100-0") != nil)
        try sync(phone, mac)
        #expect(try state(mac) == .sent)
        try sync(mac, phone)
        #expect(try state(phone) == .sent)
    }

    @Test func aNewWatchedDayReachesTheNote() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Loved it.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        // an edit made in obsidian survives
        let url = vault.appendingPathComponent("Film/Test Movie.md")
        try note().replacingOccurrences(of: "Loved it.", with: "Loved it a lot.").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        #expect(try mac.setReviewDate(100, to: "2026-03-07", vault: vault))
        #expect(try note().contains("finished_on: 2026-03-07"))
        #expect(try note().contains("Loved it a lot."))
        #expect(try mac.db.review(tmdbId: 100, mediaType: .movie, season: 0)?.body == "Loved it a lot.")
        #expect(try !mac.setReviewDate(100, to: "2026-03-07", vault: vault))
    }

    @Test func thePhonesCopyFollowsANewWatchedDay() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Loved it.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        try mac.setReviewDate(100, to: "2026-03-07", vault: vault)
        try sync(mac, phone)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.finishedOn == "2026-03-07")
        try write(phone, "Second thoughts.")
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try state(mac) == .sent)
        #expect(try note().contains("Second thoughts."))
    }

    @Test func aNewWatchedDayKeepsUnsentEdits() async throws {
        let mac = try await device()
        var r = try mac.review(for: try mac.resolve(100, .movie))
        r.body = "Sent."
        r = try await mac.sendReview(r, vault: vault).review
        r.body = "Not sent yet."
        try mac.saveReview(r, markEdited: true)
        try mac.setReviewDate(100, to: "2026-03-07", vault: vault)
        let after = try #require(try mac.db.review(tmdbId: 100, mediaType: .movie, season: 0))
        #expect(after.localEdits && after.body == "Not sent yet." && after.finishedOn == "2026-03-07")
        #expect(try note().contains("Sent.") && note().contains("finished_on: 2026-03-07"))
        #expect(try mac.syncReview(after, vault: vault).state == .inSync)
    }

    @Test func draftsStayOnThePhone() async throws {
        let phone = try await device()
        var r = try phone.phoneReview(for: try phone.resolve(100, .movie))
        r.body = "Half a thought"
        try phone.savePhoneDraft(r)
        #expect(try phone.db.outboxEntry(r.recordName) == nil)
        // neither a remote version nor a remote delete takes unsent text away
        var other = r
        other.state = .sent
        other.version = "2999"
        other.body = "Other"
        try phone.db.applyRemote([.review(other), .deleted(r.recordName)], today: "2026-03-10")
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "Half a thought")
        // a draft that never left has nothing to delete in icloud
        try phone.db.deletePhoneReview(r)
        #expect(try phone.db.outboxEntry(r.recordName) == nil)
    }

    // reviews written on the mac

    func writeOnMac(_ mac: WatchlistService, _ body: String) async throws {
        var r = try mac.review(for: try mac.resolve(100, .movie))
        r.body = body
        _ = try await mac.sendReview(r, overwrite: true, vault: vault)
    }

    @Test func aMacReviewCanBeEditedOnThePhone() async throws {
        let phone = try await device(), mac = try await device()
        try await writeOnMac(mac, "From the mac.")
        #expect(try mac.publishReviews())
        try sync(mac, phone)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "From the mac.")
        #expect(try state(phone) == .sent)
        // nothing changed, so nothing is sent again
        #expect(try !mac.publishReviews())
        #expect(try mac.db.outboxEntry("review-movie-100-0") == nil)

        try write(phone, "Edited on the phone.")
        try sync(phone, mac)
        #expect(try !mac.publishReviews())
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try state(mac) == .sent)
        #expect(try note().contains("Edited on the phone."))
        #expect(try !mac.publishReviews())
        try sync(mac, phone)

        // and back again
        try await writeOnMac(mac, "Edited on the mac.")
        #expect(try mac.publishReviews())
        try sync(mac, phone)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "Edited on the mac.")
    }

    @Test func unsentMacEditsStayOnTheMac() async throws {
        let mac = try await device()
        var r = try mac.review(for: try mac.resolve(100, .movie))
        r.body = "Draft."
        try mac.saveReview(r)
        #expect(try !mac.publishReviews())
        r = try await mac.sendReview(r, vault: vault).review
        try mac.publishReviews()
        r.body = "Not sent yet."
        try mac.saveReview(r, markEdited: true)
        #expect(try !mac.publishReviews())
        #expect(try mac.db.phoneReview(100, .movie, 0)?.body == "Draft.")
    }

    @Test func textSentWhileTheMacPublishedIsNotLost() async throws {
        let phone = try await device(), mac = try await device()
        try write(phone, "Written on the phone.")
        clock.set("2026-03-11")
        try await writeOnMac(mac, "Written on the mac.")
        try mac.publishReviews()
        try sync(mac, phone)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "Written on the phone.")
        #expect(try state(phone) == .waiting)
        try sync(phone, mac)
        try await mac.deliverPhoneReviews(vault: vault)
        #expect(try state(mac) == .exists)
        #expect(try note().contains("Written on the mac."))
        // the mac leaves the question open rather than publishing over it
        #expect(try !mac.publishReviews())
        try sync(mac, phone)
        #expect(try state(phone) == .exists)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "Written on the phone.")

        // discarding it on the phone brings the mac's review back
        try phone.db.deletePhoneReview(try #require(try phone.db.phoneReview(100, .movie, 0)))
        try sync(phone, mac)
        #expect(try mac.publishReviews())
        try sync(mac, phone)
        #expect(try phone.db.phoneReview(100, .movie, 0)?.body == "Written on the mac.")
    }

    @Test func aReviewRemovedOnTheMacLeavesThePhone() async throws {
        let phone = try await device(), mac = try await device()
        try await writeOnMac(mac, "From the mac.")
        try mac.publishReviews()
        try sync(mac, phone)
        // a mac without the review never removes it for the others
        #expect(try !phone.publishReviews())
        try mac.deleteReview(try #require(try mac.db.review(tmdbId: 100, mediaType: .movie, season: 0)))
        #expect(try mac.publishReviews())
        try sync(mac, phone)
        #expect(try state(phone) == nil)
    }

    @Test func recordNames() {
        #expect(SyncName.parse("review-movie-603-0") == .review(603, .movie, 0))
        #expect(SyncName.parse(SyncName.review(1396, .tv, 2)) == .review(1396, .tv, 2))
    }
}

@Suite("library order")
struct LibrarySortTests {
    let items: [(name: String, date: String?)] = [("Beta", "2026-01-02"), ("Zed", nil), ("Alpha", "2026-01-01"), ("Cat", nil), ("Ace", "2026-01-02")]

    func names(_ key: ((((name: String, date: String?)) -> String?))?, _ reversed: Bool) -> [String] {
        LibrarySort.sorted(items, reversed: reversed, name: { $0.name }, key: key).map(\.name)
    }

    @Test func titlesRunBothWays() {
        #expect(names(nil, false) == ["Ace", "Alpha", "Beta", "Cat", "Zed"])
        #expect(names(nil, true) == ["Zed", "Cat", "Beta", "Alpha", "Ace"])
    }

    @Test func missingDatesStayLast() {
        #expect(names({ $0.date }, false) == ["Ace", "Beta", "Alpha", "Cat", "Zed"])
        #expect(names({ $0.date }, true) == ["Alpha", "Ace", "Beta", "Cat", "Zed"])
    }
}

@Suite("library names")
struct LibraryNameTests {
    @Test func colonsAndDashesFindEachOther() {
        #expect(LibrarySearch.matches("dune: part two", "Dune - Part Two"))
        #expect(LibrarySearch.matches("dune - part two", "Dune: Part Two"))
        #expect(LibrarySearch.matches("spider man", "Spider-Man: No Way Home"))
        #expect(!LibrarySearch.matches("dune: part one", "Dune: Part Two"))
        // punctuation alone does not match everything
        #expect(!LibrarySearch.matches("-", "Heat"))
    }

    @Test func namesComeFromSavedDetails() async throws {
        let mock = MockTransport()
        mock.on("movie/100", Fixture.movie(release: "2026-03-06"))
        let clock = Clock("2026-03-10")
        let s = try makeService(mock, clock)
        #expect(try s.db.cachedName(.movie, 100) == nil)
        let summary = try await s.summary(.movie, 100)
        #expect(summary.name == "Test Movie")
        // still there once the details are too old to use for anything else
        clock.set("2027-03-10")
        #expect(try s.db.cachedName(.movie, 100) == "Test Movie")
        #expect(try s.db.cachedName(.tv, 100) == nil)
    }
}
