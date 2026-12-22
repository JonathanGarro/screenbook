import Foundation

// links to other titles mentioned in a review

/// a note a review could link to: a movie, a season, or a show, series, or creator in the index folder
public struct TitleTarget: Hashable, Sendable {
    public var name: String
    /// what goes inside [[ ]]: the name, or the note's path when another note in the vault shares its name
    public var link: String
    /// the ways a review might write it
    public var terms: [String]

    public init(name: String, link: String? = nil, terms: [String]? = nil) {
        self.name = name
        self.link = link ?? name
        self.terms = terms ?? [name]
    }
}

/// words in a review that could become [[links]] to other titles
public enum TitleLinks {
    public struct Suggestion: Hashable, Sendable {
        /// where the words are, as character offsets
        public var range: Range<Int>
        public var text: String
        public var target: TitleTarget

        /// [[Name]], or [[Name|words]] when the review writes it differently
        public var markup: String { text == target.link ? "[[\(text)]]" : "[[\(target.link)|\(text)]]" }
    }

    /// the first mention of each title that the text does not link yet, in text order. matching is case sensitive
    /// on whole words. `excluding` takes note names to leave out, such as the review's own.
    public static func find(in text: String, targets: [TitleTarget], excluding: [String] = []) -> [Suggestion] {
        let chars = plain(text)
        var taken = protectedRanges(text)
        let skip = linkedNames(text).union(excluding.map(key))
        var terms: [(term: [Character], target: TitleTarget)] = []
        for t in targets where !skip.contains(key(t.name)) {
            for term in t.terms where term.count >= 2 { terms.append((plain(term), t)) }
        }
        // longest first, so "Inside Out 2" wins over "Inside Out"
        terms.sort { $0.term.count > $1.term.count }

        var found: [Suggestion] = [], suggested = Set<TitleTarget>()
        let original = Array(text)
        for (term, target) in terms where !suggested.contains(target) {
            var from = 0
            while let at = index(of: term, in: chars, from: from) {
                from = at + 1
                let r = at..<(at + term.count)
                guard isWhole(chars, r), !taken.contains(where: { $0.overlaps(r) }), readsAsTitle(chars, r) else { continue }
                found.append(Suggestion(range: r, text: String(original[r]), target: target))
                taken.append(r)
                suggested.insert(target)
                break
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// swaps the words for their link, or nil when the text no longer has them there
    public static func apply(_ s: Suggestion, to text: String) -> String? {
        var chars = Array(text)
        guard s.range.upperBound <= chars.count, String(chars[s.range]) == s.text else { return nil }
        chars.replaceSubrange(s.range, with: Array(s.markup))
        return String(chars)
    }

    // helpers

    /// a note name for comparing: any case, either apostrophe
    private static func key(_ name: String) -> String { String(plain(name)).lowercased() }

    /// curly apostrophes match straight ones; the length stays the same, so offsets do too
    private static func plain(_ s: String) -> [Character] { s.map { $0 == "’" || $0 == "‘" ? "'" : $0 } }

    /// several words are enough on their own. a single word ("It", "Us", "Dune") is also ordinary english, so it has
    /// to be set off with italics or quotes, or be a capitalized word inside a sentence and not part of a longer name.
    private static func readsAsTitle(_ chars: [Character], _ r: Range<Int>) -> Bool {
        let term = chars[r]
        if term.contains(" ") { return term.contains { $0.isUppercase || $0.isNumber } }
        if r.lowerBound > 0, r.upperBound < chars.count {
            let pair = (chars[r.lowerBound - 1], chars[r.upperBound])
            if [("*", "*"), ("_", "_"), ("\"", "\""), ("“", "”"), ("'", "'")].contains(where: { $0 == pair }) { return true }
        }
        guard term.count >= 4, term.first?.isUppercase == true, !startsSentence(chars, r.lowerBound) else { return false }
        return !continuesName(chars, r)
    }

    private static func startsSentence(_ chars: [Character], _ at: Int) -> Bool {
        var k = at - 1
        while k >= 0, " \t\"“'*_(".contains(chars[k]) { k -= 1 }
        return k < 0 || chars[k].isNewline || ".!?:#>-…".contains(chars[k])
    }

    /// true beside another capitalized word, as in "10 Cloverfield Lane". a possessive before it is fine: "HBO's Westworld".
    private static func continuesName(_ chars: [Character], _ r: Range<Int>) -> Bool {
        if r.upperBound + 1 < chars.count, chars[r.upperBound] == " ", chars[r.upperBound + 1].isUppercase { return true }
        guard r.lowerBound >= 2, chars[r.lowerBound - 1] == " ", chars[r.lowerBound - 2].isLetter else { return false }
        var k = r.lowerBound - 2
        while k > 0, chars[k - 1].isLetter || chars[k - 1] == "'" { k -= 1 }
        let word = chars[k..<(r.lowerBound - 1)]
        return word.first?.isUppercase == true && !word.contains("'")
    }

    /// links, embeds, code, web addresses, and headings
    private static func protectedRanges(_ text: String) -> [Range<Int>] {
        text.matches(of: #/!?\[\[[^\]]*\]\]|\[[^\]]*\]\([^)]*\)|`[^`]*`|https?://\S+|(?m:^#{1,6}\s.*$)/#).map { m in
            let lo = text.distance(from: text.startIndex, to: m.range.lowerBound)
            return lo..<(lo + text[m.range].count)
        }
    }

    private static func linkedNames(_ text: String) -> Set<String> {
        Set(text.matches(of: #/\[\[([^\]|#]+)/#).map { m in
            (m.1.split(separator: "/").last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        }.map(key))
    }

    private static func index(of term: [Character], in chars: [Character], from: Int) -> Int? {
        guard let first = term.first, chars.count >= term.count else { return nil }
        var i = from
        while i <= chars.count - term.count {
            if chars[i] == first, chars[i..<(i + term.count)].elementsEqual(term) { return i }
            i += 1
        }
        return nil
    }

    private static func isWhole(_ chars: [Character], _ r: Range<Int>) -> Bool {
        func wordy(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        return !(r.lowerBound > 0 && wordy(chars[r.lowerBound - 1])) && !(r.upperBound < chars.count && wordy(chars[r.upperBound]))
    }
}

extension WatchlistService {
    /// the notes reviews can link to: the index folder's, except genre and theme hubs, then movies and tv.
    /// a show with no index note goes by its first reviewed season.
    public func titleTargets(vault explicit: URL? = nil) throws -> [TitleTarget] {
        let vault = try vaultURL(explicit)
        var copies: [String: Int] = [:]
        for url in NoteRename.vaultNotes(vault) { copies[url.deletingPathExtension().lastPathComponent.lowercased(), default: 0] += 1 }

        var out: [TitleTarget] = [], used = Set<String>(), seasons: [(show: String, season: Int, target: TitleTarget)] = []
        for folder in [config.obsidianIndexFolder, config.obsidianFilmFolder, config.obsidianTVFolder] {
            let path = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard !path.isEmpty else { continue }
            for url in NoteRename.vaultNotes(vault.appendingPathComponent(path)).sorted(by: { $0.path < $1.path }) {
                let name = url.deletingPathExtension().lastPathComponent
                // the index note comes first, so it wins a name it shares with a title
                guard !used.contains(name.lowercased()) else { continue }
                let props = ObsidianNote.head(url).map { ObsidianNote.parse($0).properties } ?? []
                let type = props.first { $0.key == "type" }.map { ObsidianNote.scalar($0.value) }
                if type == "Genre" || type == "Theme" { continue }
                used.insert(name.lowercased())
                let link = copies[name.lowercased(), default: 0] > 1
                    ? ObsidianNote.relative(url, to: vault).map { ($0 as NSString).deletingPathExtension } ?? name : name
                let base = NoteImport.splitYear(name).name
                var terms = [name, base, base.replacingOccurrences(of: " - ", with: ": ")]
                terms += props.first { $0.key == "aliases" }.map { ObsidianNote.listItems($0).map(\.name) } ?? []
                var seen = Set<String>()
                let target = TitleTarget(name: name, link: link, terms: terms.filter { !$0.isEmpty && seen.insert($0).inserted })
                out.append(target)
                let (show, season) = NoteImport.splitSeason(name)
                if show != name, !show.isEmpty { seasons.append((show, season, target)) }
            }
        }
        for s in seasons.sorted(by: { $0.season < $1.season }) where used.insert(s.show.lowercased()).inserted {
            if let i = out.firstIndex(of: s.target) { out[i].terms.append(s.show) }
        }
        return out
    }

    /// names a review should not be offered: its own note, its show, and what it already connects to
    public static func ownTitles(_ r: Review) -> [String] {
        let note = ObsidianNote.filename(r.noteTitle)
        return [note, NoteImport.splitSeason(note).show, ObsidianNote.linkedName(r.connectedTo) ?? ""].filter { !$0.isEmpty }
    }
}
