import CryptoKit
import Foundation

// reviews written on the iphone.
// the phone cannot reach the vault, so it sends the review through icloud and the mac writes the note, the
// same way as a review written there. the mac then answers on the same record: sent, exists (a different
// review is already there, so the phone asks before replacing it), or failed (the mac keeps trying).
// reviews written on the mac travel the other way on the same records, already marked sent, so the phone can
// show and edit them.

// schema

let phoneReviewSchemaSQL = """
create table if not exists phone_reviews (
    tmdb_id integer not null,
    media_type text not null,
    season integer not null default 0,
    title_name text not null,
    note_title text not null,
    rating real,
    finished_on text,
    body text not null default '',
    rewatch integer not null default 0,
    base text not null default '',
    replace_note integer not null default 0,
    version text not null default '',
    state text not null,
    message text,
    queued_at text not null default '',
    primary key (tmdb_id, media_type, season)
);
-- what this mac last gave the phone for each of its reviews. it is not synced: only a change made here is
-- published, so two macs with different copies do not keep answering each other.
create table if not exists published_reviews (
    tmdb_id integer not null,
    media_type text not null,
    season integer not null default 0,
    mark text not null,
    primary key (tmdb_id, media_type, season)
);
create trigger if not exists sync_review_insert after insert on phone_reviews
when (select value from meta where key = 'sync_applying') is null and new.state <> 'draft'
begin
    delete from sync_outbox where record_name = 'review-' || new.media_type || '-' || new.tmdb_id || '-' || new.season;
    insert into sync_outbox values ('review-' || new.media_type || '-' || new.tmdb_id || '-' || new.season, 'save', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
end;
create trigger if not exists sync_review_update after update on phone_reviews
when (select value from meta where key = 'sync_applying') is null and new.state <> 'draft'
begin
    delete from sync_outbox where record_name = 'review-' || new.media_type || '-' || new.tmdb_id || '-' || new.season;
    insert into sync_outbox values ('review-' || new.media_type || '-' || new.tmdb_id || '-' || new.season, 'save', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
end;
create trigger if not exists sync_review_delete after delete on phone_reviews
when (select value from meta where key = 'sync_applying') is null and old.version <> ''
begin
    delete from sync_outbox where record_name = 'review-' || old.media_type || '-' || old.tmdb_id || '-' || old.season;
    insert into sync_outbox values ('review-' || old.media_type || '-' || old.tmdb_id || '-' || old.season, 'delete', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
end;
"""

// model

public struct PhoneReview: Equatable, Identifiable, Sendable {
    public enum State: String, Sendable {
        /// only on the phone, not sent
        case draft
        /// sent, and not yet answered by the mac
        case waiting
        /// in the vault
        case sent
        /// the mac has a different review of this, so nothing was written
        case exists
        /// the mac could not write it; it tries again by itself
        case failed
    }

    public var tmdbId: Int
    public var mediaType: MediaType
    /// 0 for movies
    public var season: Int
    /// the movie's or show's name, for a title the mac does not track
    public var titleName: String
    public var noteTitle: String
    public var rating: Double?
    public var finishedOn: String?
    public var body: String
    public var rewatch: Bool
    /// fingerprints of the versions sent from here before. the mac replaces a review only when it is one of these.
    public var base: [String]
    /// the person chose to replace whatever the mac has
    public var replace: Bool
    /// when this text was sent, from the phone's clock; empty until the first send. the later version wins.
    public var version: String
    public var state: State
    public var message: String?

    public var id: String { "\(mediaType.rawValue)-\(tmdbId)-\(season)" }
    public var recordName: String { SyncName.review(tmdbId, mediaType, season) }
    public var isAnswered: Bool { state != .waiting && state != .draft }

    public init(tmdbId: Int, mediaType: MediaType, season: Int = 0, titleName: String, noteTitle: String,
                rating: Double? = nil, finishedOn: String? = nil, body: String = "", rewatch: Bool = false,
                base: [String] = [], replace: Bool = false, version: String = "", state: State = .draft,
                message: String? = nil) {
        self.tmdbId = tmdbId
        self.mediaType = mediaType
        self.season = season
        self.titleName = titleName
        self.noteTitle = noteTitle
        self.rating = rating
        self.finishedOn = finishedOn
        self.body = body
        self.rewatch = rewatch
        self.base = base
        self.replace = replace
        self.version = version
        self.state = state
        self.message = message
    }

    /// true when what the person wrote is the same, whatever became of it
    public func sameText(as other: PhoneReview) -> Bool { fingerprint == other.fingerprint }

    /// a hash of what the person wrote
    public var fingerprint: String {
        Self.fingerprint(rating: rating, finishedOn: finishedOn, rewatch: rewatch, body: body)
    }

    static func fingerprint(_ r: Review) -> String {
        fingerprint(rating: r.rating, finishedOn: r.finishedOn, rewatch: r.rewatch, body: r.body)
    }

    private static func fingerprint(rating: Double?, finishedOn: String?, rewatch: Bool, body: String) -> String {
        let text = [rating.map(ObsidianNote.number) ?? "", finishedOn ?? "", rewatch ? "1" : "0",
                    body.trimmingCharacters(in: .whitespacesAndNewlines)].joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

// queries

extension Database {
    public func phoneReviews() throws -> [PhoneReview] {
        try query("select * from phone_reviews order by version").map(Database.phoneReview(from:))
    }

    public func phoneReview(_ id: Int, _ type: MediaType, _ season: Int) throws -> PhoneReview? {
        try query("select * from phone_reviews where tmdb_id = ? and media_type = ? and season = ?",
                  [.of(id), .text(type.rawValue), .of(season)]).first.map(Database.phoneReview(from:))
    }

    public func upsertPhoneReview(_ r: PhoneReview, at now: Date = Date()) throws {
        try execute("""
            insert into phone_reviews (tmdb_id, media_type, season, title_name, note_title, rating, finished_on, body,
                rewatch, base, replace_note, version, state, message, queued_at)
            values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            on conflict (tmdb_id, media_type, season) do update set
                title_name = excluded.title_name, note_title = excluded.note_title, rating = excluded.rating,
                finished_on = excluded.finished_on, body = excluded.body, rewatch = excluded.rewatch,
                base = excluded.base, replace_note = excluded.replace_note, version = excluded.version,
                state = excluded.state, message = excluded.message, queued_at = excluded.queued_at
            """, [
                .of(r.tmdbId), .text(r.mediaType.rawValue), .of(r.season), .text(r.titleName), .text(r.noteTitle),
                r.rating.map { .double($0) } ?? .null, .of(r.finishedOn), .text(r.body), .of(r.rewatch),
                .text(r.base.joined(separator: ",")), .of(r.replace), .text(r.version), .text(r.state.rawValue),
                .of(r.message), .text(DateText.timestamp(now)),
            ])
    }

    public func deletePhoneReview(_ r: PhoneReview) throws {
        try execute("delete from phone_reviews where tmdb_id = ? and media_type = ? and season = ?",
                    [.of(r.tmdbId), .text(r.mediaType.rawValue), .of(r.season)])
    }

    func publishedReviews() throws -> [String: (tmdbId: Int, mediaType: MediaType, season: Int, mark: String)] {
        var out: [String: (tmdbId: Int, mediaType: MediaType, season: Int, mark: String)] = [:]
        for r in try query("select * from published_reviews") {
            guard let id = r.int("tmdb_id"), let type = r.string("media_type").flatMap(MediaType.init(rawValue:)),
                  let season = r.int("season") else { continue }
            out["\(type.rawValue)-\(id)-\(season)"] = (id, type, season, r.string("mark") ?? "")
        }
        return out
    }

    func setPublished(_ id: Int, _ type: MediaType, _ season: Int, mark: String?) throws {
        if let mark {
            try execute("insert or replace into published_reviews (tmdb_id, media_type, season, mark) values (?, ?, ?, ?)",
                        [.of(id), .text(type.rawValue), .of(season), .text(mark)])
        } else {
            try execute("delete from published_reviews where tmdb_id = ? and media_type = ? and season = ?",
                        [.of(id), .text(type.rawValue), .of(season)])
        }
    }

    /// sends reviews again that the mac has not answered for a while. a mac app from before this feature skips
    /// the record and is never handed it again otherwise, and sending twice does no harm.
    public func requeueWaitingReviews(sentBefore date: Date, now: Date = Date()) throws {
        try execute("""
            update phone_reviews set queued_at = ? where state = 'waiting' and queued_at < ?
                and 'review-' || media_type || '-' || tmdb_id || '-' || season not in (select record_name from sync_outbox)
            """, [.text(DateText.timestamp(now)), .text(DateText.timestamp(date))])
    }

    /// takes in a review record from another device. called while triggers are off.
    func applyPhoneReview(_ r: PhoneReview) throws {
        let pending = try outboxEntry(r.recordName)
        if pending?.isDelete == true { return }
        if let local = try phoneReview(r.tmdbId, r.mediaType, r.season) {
            // unsent text on this phone is never replaced
            if local.state == .draft { return }
            // ours is newer, or already has an answer that this record is missing: send ours again
            let ours = local.version > r.version
                || (local.version == r.version && local.isAnswered && (!r.isAnswered || pending != nil))
            if ours {
                if pending == nil {
                    try execute("insert into sync_outbox values (?, 'save', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
                                [.text(r.recordName)])
                }
                return
            }
            // the mac published its own review before it saw ours. ours goes again as the newer one, so the mac
            // answers it (and asks before replacing anything) instead of our text being lost here.
            if local.state == .waiting, r.state == .sent, r.version > local.version, !r.base.contains(local.fingerprint) {
                var mine = local
                mine.version = r.version + "+"
                try upsertPhoneReview(mine)
                try clearOutbox(r.recordName)
                try execute("insert into sync_outbox values (?, 'save', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
                            [.text(r.recordName)])
                return
            }
        }
        try upsertPhoneReview(r)
        try clearOutbox(r.recordName)
    }

    static func phoneReview(from r: Row) -> PhoneReview {
        var rating: Double?
        if case .double(let v) = r["rating"] { rating = v }
        if case .int(let v) = r["rating"] { rating = Double(v) }
        return PhoneReview(
            tmdbId: r.int("tmdb_id") ?? 0,
            mediaType: MediaType(rawValue: r.string("media_type") ?? "") ?? .movie,
            season: r.int("season") ?? 0,
            titleName: r.string("title_name") ?? "",
            noteTitle: r.string("note_title") ?? "",
            rating: rating,
            finishedOn: r.string("finished_on"),
            body: r.string("body") ?? "",
            rewatch: r.bool("rewatch"),
            base: (r.string("base") ?? "").split(separator: ",").map(String.init),
            replace: r.bool("replace_note"),
            version: r.string("version") ?? "",
            state: PhoneReview.State(rawValue: r.string("state") ?? "") ?? .draft,
            message: r.string("message")
        )
    }
}

// phone side

extension WatchlistService {
    /// what was last written here for a movie or season, or a new draft with the same defaults as on the mac
    public func phoneReview(for t: Title, season: Int = 0) throws -> PhoneReview {
        let s = t.mediaType == .movie ? 0 : season
        if let saved = try db.phoneReview(t.tmdbId, t.mediaType, s) { return saved }
        let draft = try review(for: t, season: s)
        return PhoneReview(tmdbId: t.tmdbId, mediaType: t.mediaType, season: s, titleName: t.title,
                           noteTitle: draft.noteTitle, finishedOn: draft.finishedOn)
    }

    /// keeps the text on this phone. a version still waiting to upload is held back too.
    @discardableResult
    public func savePhoneDraft(_ r: PhoneReview) throws -> PhoneReview {
        var r = r
        r.state = .draft
        r.message = nil
        r.replace = false
        try db.upsertPhoneReview(r, at: now())
        try db.clearOutbox(r.recordName)
        return r
    }

    /// queues the review for the mac. replace lets it take the place of a different review there.
    @discardableResult
    public func sendPhoneReview(_ r: PhoneReview, replace: Bool = false) throws -> PhoneReview {
        var r = r
        r.state = .waiting
        r.message = nil
        r.replace = replace
        r.stamp(at: now())
        try db.upsertPhoneReview(r, at: now())
        return r
    }
}

extension PhoneReview {
    /// marks the text as the newest version, and as one the mac may replace later
    mutating func stamp(at date: Date) {
        let mark = fingerprint
        base = Array((base.filter { $0 != mark } + [mark]).suffix(20))
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // never earlier than the last version, even if the clock was set back
        let stamp = f.string(from: date)
        version = stamp > version ? stamp : version + "+"
    }
}

// mac side

extension WatchlistService {
    /// gives the phone this mac's reviews: new ones, ones that changed here, and removals. only what is in the
    /// vault goes, so drafts and unsent edits stay on the mac. returns true when anything changed.
    @discardableResult
    public func publishReviews() throws -> Bool {
        let mine = try db.allReviews()
        let onPhone = Dictionary(try db.phoneReviews().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let published = try db.publishedReviews()
        var changed = false
        try db.transaction {
            for r in mine where r.isSent && !r.localEdits {
                let mark = PhoneReview.fingerprint(r) + "|" + r.noteTitle
                let old = onPhone[r.id]
                if old != nil, published[r.id]?.mark == mark { continue }
                // text from the phone that is not in the vault yet is answered first
                if let old, old.state != .sent { continue }
                if old.map({ $0.fingerprint + "|" + $0.noteTitle }) != mark {
                    let name = try db.title(tmdbId: r.tmdbId, mediaType: r.mediaType)?.title
                    var p = PhoneReview(tmdbId: r.tmdbId, mediaType: r.mediaType, season: r.season,
                                        titleName: name ?? old?.titleName ?? r.noteTitle, noteTitle: r.noteTitle,
                                        rating: r.rating, finishedOn: r.finishedOn, body: r.body, rewatch: r.rewatch,
                                        base: old?.base ?? [], version: old?.version ?? "", state: .sent)
                    p.stamp(at: now())
                    try db.upsertPhoneReview(p, at: now())
                    changed = true
                }
                try db.setPublished(r.tmdbId, r.mediaType, r.season, mark: mark)
            }
            // reviews removed here since they were published
            let kept = Set(mine.map(\.id))
            for (id, p) in published where !kept.contains(id) {
                if let old = onPhone[id], old.state == .sent {
                    try db.deletePhoneReview(old)
                    changed = true
                }
                try db.setPublished(p.tmdbId, p.mediaType, p.season, mark: nil)
            }
        }
        return changed
    }

    /// writes reviews from the iphone into the vault and records the answer for the phone.
    /// returns true when anything changed.
    @discardableResult
    public func deliverPhoneReviews(omdb: OMDbClient? = nil, vault explicit: URL? = nil) async throws -> Bool {
        var changed = false
        for r in try db.phoneReviews() where r.state == .waiting || r.state == .failed {
            var answer = r
            do {
                (answer.state, answer.message) = try await deliver(r, omdb: omdb, vault: explicit)
            } catch {
                (answer.state, answer.message) = (.failed, error.localizedDescription)
            }
            // a newer version may have arrived meanwhile; it gets its own answer
            guard answer != r, try db.phoneReview(r.tmdbId, r.mediaType, r.season) == r else { continue }
            try db.upsertPhoneReview(answer, at: now())
            changed = true
        }
        return changed
    }

    private func deliver(_ r: PhoneReview, omdb: OMDbClient?, vault explicit: URL?) async throws -> (PhoneReview.State, String?) {
        let vault = try vaultURL(explicit)
        var existing = try db.review(tmdbId: r.tmdbId, mediaType: r.mediaType, season: r.season)
        if let saved = existing {
            // compare with the note as it is now, including edits made in obsidian
            let (current, state, _) = try syncReview(saved, vault: vault)
            existing = current
            let same = PhoneReview.fingerprint(current)
            if current.isSent, state == .inSync, !current.localEdits, same == r.fingerprint { return (.sent, nil) }
            let blank = !current.isSent && current.rating == nil
                && current.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !r.replace, !blank, state == .conflict || !r.base.contains(same) {
                return (.exists, current.isSent
                        ? "Obsidian already has a different review: \(current.noteTitle)."
                        : "There is a different draft of this review on your Mac.")
            }
        }

        var out: Review
        if let existing {
            out = existing
        } else {
            let t = try db.title(tmdbId: r.tmdbId, mediaType: r.mediaType)
                ?? Title(tmdbId: r.tmdbId, mediaType: r.mediaType, title: r.titleName, addedOn: today)
            out = try review(for: t, season: r.season)
            out.noteTitle = r.noteTitle
            // what the mac's editor fills in for a new review
            if r.mediaType == .movie { out.seriesIndex = (try? await seriesPosition(tmdbId: r.tmdbId))?.index }
            if let context = try tagContext(for: out, vault: vault), context.current.genres.isEmpty,
               let genres = try? await tagSuggestions(for: out, themes: []).genres, !genres.isEmpty {
                var mine = context.current
                mine.genres = genres
                out.tagEdits = TagEdits(base: context.current, mine: mine)
            }
        }
        out.rating = r.rating
        out.finishedOn = r.finishedOn
        out.rewatch = r.rewatch
        out.body = r.body
        do {
            _ = try await sendReview(out, overwrite: r.replace, omdb: omdb, vault: vault)
            return (.sent, nil)
        } catch let e as ReviewError {
            if case .noteExists = e { return (.exists, e.localizedDescription) }
            throw e
        }
    }
}
