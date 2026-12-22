import Foundation

// genres and themes

/// the genre and theme hub notes a review links to, by name
public struct NoteTags: Codable, Hashable, Sendable {
    public var genres: [String]
    public var themes: [String]

    public init(genres: [String] = [], themes: [String] = []) {
        self.genres = genres
        self.themes = themes
    }
}

/// genre and theme choices made in screenbook that the note does not have yet. it keeps what the note said when
/// they were made, so sending adds and removes only what you changed and leaves later obsidian edits alone.
public struct TagEdits: Codable, Hashable, Sendable {
    public var base: NoteTags
    public var mine: NoteTags

    public init(base: NoteTags, mine: NoteTags) {
        self.base = base
        self.mine = mine
    }

    public func applied(to current: NoteTags) -> NoteTags {
        NoteTags(genres: Self.merge(current.genres, base.genres, mine.genres),
                 themes: Self.merge(current.themes, base.themes, mine.themes))
    }

    private static func merge(_ current: [String], _ base: [String], _ mine: [String]) -> [String] {
        var out = current.filter { !base.containsTag($0) || mine.containsTag($0) }
        for name in mine where !base.containsTag(name) && !out.containsTag(name) { out.append(name) }
        return out
    }
}

extension [String] {
    /// note names ignore case, as obsidian's links do
    public func containsTag(_ name: String) -> Bool {
        contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// what tmdb says about a title, in the vault's terms
public struct TagSuggestions: Hashable, Sendable {
    /// a tmdb tv genre that covers two, for the user to settle
    public struct Choice: Hashable, Sendable {
        public var label: String
        public var options: [String]
    }

    public var genres: [String] = []
    public var choices: [Choice] = []
    public var themes: [String] = []

    public init() {}

    /// drama and tv movie are left out: drama fits so many titles that the link says nothing
    static let skipped: Set<String> = ["Drama", "TV Movie", "News", "Reality", "Soap", "Talk"]
    static let renamed = ["Western": "Westerns", "Kids": "Family"]
    static let combined = ["Sci-Fi & Fantasy": ["Science Fiction", "Fantasy"],
                           "Action & Adventure": ["Action", "Adventure"],
                           "War & Politics": ["War"]]

    /// tmdb keywords that point to a theme under another name
    static let keywordThemes: [String: [String]] = [
        "Alien Contact": ["alien invasion", "alien contact", "first contact", "extraterrestrial life"],
        "Artificial Intelligence": ["artificial intelligence (a.i.)", "android", "robot", "sentient robot"],
        "Biopic": ["biography"],
        "Dystopia": ["dystopia"],
        "Espionage": ["spy", "secret agent"],
        "Heist": ["bank robbery", "bank heist"],
        "Murder Mystery": ["whodunit"],
        "Nature Documentary": ["wildlife"],
        "Politics and Journalism": ["politics", "journalist", "journalism"],
        "Post-Apocalyptic": ["post-apocalyptic future", "post-apocalypse", "zombie apocalypse"],
        "Satire": ["political satire", "social satire"],
        "Serial Killers": ["serial killer"],
        "Space Exploration": ["space travel", "astronaut", "nasa", "space mission"],
        "Sports": ["sports documentary", "boxing", "american football", "basketball"],
        "Superhero": ["super power"],
        "Survival": ["survival at sea", "wilderness survival"],
        "Time Travel": ["time loop"],
    ]

    /// themes come only from the ones the vault already has
    public static func make(genres tmdb: [String], keywords: [String], themes known: [String]) -> TagSuggestions {
        var out = TagSuggestions()
        for g in tmdb where !skipped.contains(g) {
            if let options = combined[g] {
                out.choices.append(Choice(label: g, options: options))
            } else {
                let name = renamed[g] ?? g
                if !out.genres.contains(name) { out.genres.append(name) }
            }
        }
        // a plain genre beside a combined one already settles it
        out.choices.removeAll { c in c.options.contains { out.genres.contains($0) } }
        let words = Set(keywords.map { $0.lowercased() })
        out.themes = known.filter { theme in
            words.contains(theme.lowercased()) || (keywordThemes[theme] ?? []).contains { words.contains($0) }
        }
        return out
    }
}

/// everything the review editor needs for its genre and theme fields
public struct TagContext: Sendable {
    /// what the note, or the show's index note, has now
    public var current: NoteTags
    /// every genre and theme hub in the index folder
    public var known: NoteTags
    /// true when the tags live on the show's index note instead of the season's
    public var onShowNote: Bool
}

// frontmatter lists

extension ObsidianNote {
    static let genreKey = "genre"
    static let themesKey = "themes"

    /// "'[[folder/Heist|heists]]'" becomes "Heist"
    static func tagName(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        var v = scalar(t)
        if t.hasPrefix("'") { v = v.replacingOccurrences(of: "''", with: "'") }
        if v.hasPrefix("[["), v.hasSuffix("]]") {
            v = String(v.dropFirst(2).dropLast(2)).components(separatedBy: "|")[0].components(separatedBy: "#")[0]
            v = v.components(separatedBy: "/").last ?? v
        }
        return v.trimmingCharacters(in: .whitespaces)
    }

    /// a list property's items, each with its raw yaml. reads block lists, ["a", "b"], and single values.
    static func listItems(_ p: Property) -> [(name: String, raw: String)] {
        var raws: [String]
        if p.lines.count > 1 {
            raws = p.lines.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        } else if p.value.hasPrefix("["), !p.value.hasPrefix("[["), p.value.hasSuffix("]") {
            raws = splitFlow(String(p.value.dropFirst().dropLast()))
        } else {
            raws = [p.value]
        }
        raws = raws.filter { !tagName($0).isEmpty }
        return raws.map { (tagName($0), $0) }
    }

    /// splits on commas outside quotes
    private static func splitFlow(_ s: String) -> [String] {
        var out = [""], quote: Character?
        for ch in s {
            if let q = quote { if ch == q { quote = nil } } else if ch == "\"" || ch == "'" { quote = ch }
            if ch == ",", quote == nil { out.append("") } else { out[out.count - 1].append(ch) }
        }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    public static func tags(in text: String) -> NoteTags {
        let props = parse(text).properties
        func names(_ key: String) -> [String] { props.first { $0.key == key }.map { listItems($0).map(\.name) } ?? [] }
        return NoteTags(genres: names(genreKey), themes: names(themesKey))
    }

    /// writes genre and themes as lists of links, before watchlist_id. items already there keep their exact text,
    /// and a property that would not change is not touched.
    public static func setTags(_ text: String, _ tags: NoteTags) -> String {
        var (props, body) = parse(text)
        let hadFrontmatter = !props.isEmpty || text.hasPrefix("---")
        var changed = false
        for (key, names) in [(genreKey, tags.genres), (themesKey, tags.themes)] {
            let at = props.firstIndex { $0.key == key }
            let old = at.map { listItems(props[$0]) } ?? []
            if old.map(\.name) == names { continue }
            changed = true
            guard !names.isEmpty else {
                if let at { props.remove(at: at) }
                continue
            }
            let items = names.map { n in "  - " + (old.first { $0.name == n }?.raw ?? yaml("[[\(n)]]")) }
            let new = Property(key: key, lines: ["\(key):"] + items)
            if let at {
                props[at] = new
            } else {
                props.insert(new, at: props.firstIndex { $0.key == idKey } ?? props.count)
            }
        }
        guard changed else { return text }
        return "---\n" + props.flatMap(\.lines).joined(separator: "\n") + "\n---\n" + (hadFrontmatter ? body : text)
    }

    /// a genre or theme hub in the same minimal style as a show's index note, with any shared text below the title
    static func hubNote(name: String, type: String, body: String = "") -> String {
        "---\ntype: \(type)\n---\n# \(name)\n" + (body.isEmpty ? "" : "\n\(body)\n")
    }

    /// what a hub note says below its title
    static func hubBody(_ text: String) -> String {
        var lines = parse(text).body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// the note name inside a connected_to value, without its folder or alias
    static func linkedName(_ connectedTo: String?) -> String? {
        guard let link = wikiLink(connectedTo) else { return nil }
        let name = tagName(link)
        return name.isEmpty ? nil : filename(name)
    }
}

// service

extension WatchlistService {
    private var indexFolder: String {
        config.obsidianIndexFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    /// genres and themes link to hub notes in the index folder, so they are off without one
    public var tagsEnabled: Bool { !indexFolder.isEmpty }

    /// the show's index note, for a season or miniseries named after it. a series linked to a wider franchise,
    /// such as WandaVision to Marvel, keeps its own tags.
    func showNote(for r: Review, vault: URL) -> URL? {
        guard r.mediaType == .tv, tagsEnabled, let name = ObsidianNote.linkedName(r.connectedTo),
              case let show = NoteImport.normalize(name), !show.isEmpty,
              NoteImport.normalize(NoteImport.splitSeason(r.noteTitle).show) == show else { return nil }
        return vault.appendingPathComponent(indexFolder).appendingPathComponent(name + ".md")
    }

    /// the genre and theme hubs in the index folder
    public func knownTags(vault explicit: URL? = nil) throws -> NoteTags {
        guard tagsEnabled else { return NoteTags() }
        var out = NoteTags()
        for url in NoteRename.vaultNotes(try vaultURL(explicit).appendingPathComponent(indexFolder)) {
            guard let head = ObsidianNote.head(url),
                  let type = ObsidianNote.parse(head).properties.first(where: { $0.key == "type" }) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            switch ObsidianNote.scalar(type.value) {
            case "Genre": out.genres.append(name)
            case "Theme": out.themes.append(name)
            default: break
            }
        }
        out.genres.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        out.themes.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return out
    }

    /// nil when no index folder is set
    public func tagContext(for r: Review, vault explicit: URL? = nil) throws -> TagContext? {
        guard tagsEnabled else { return nil }
        let vault = try vaultURL(explicit)
        let show = showNote(for: r, vault: vault)
        var url = show
        if url == nil, r.isSent { url = try locateNote(r, vault: vault).map { vault.appendingPathComponent($0) } }
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return TagContext(current: text.map(ObsidianNote.tags(in:)) ?? NoteTags(), known: try knownTags(vault: vault),
                          onShowNote: show != nil)
    }

    /// genres and theme ideas from tmdb. keywords only add suggestions, so a failure there is ignored.
    public func tagSuggestions(for r: Review, themes known: [String]) async throws -> TagSuggestions {
        guard let client else { throw TMDBError.missingAPIKey }
        let genres = r.mediaType == .movie
            ? try await client.movie(r.tmdbId, ttl: CacheTTL.providers).genres
            : try await client.tv(r.tmdbId, ttl: CacheTTL.providers).genres
        let keywords = (try? await client.keywords(r.mediaType, r.tmdbId)) ?? []
        return TagSuggestions.make(genres: (genres ?? []).map(\.name), keywords: keywords, themes: known)
    }

    /// why a new genre or theme can't use this name, or nil when it can. links go by name, so a second note
    /// with the same name would take some of them.
    public func newTagProblem(_ name: String, vault explicit: URL? = nil) throws -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "Type a name." }
        guard ObsidianNote.filename(clean) == clean else { return "Leave out characters a note name can't have, such as : / ? and #." }
        let vault = try vaultURL(explicit)
        let taken = NoteRename.vaultNotes(vault).first {
            $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(clean) == .orderedSame
        }
        guard let taken else { return nil }
        return "Your vault already has a note with that name: \(ObsidianNote.relative(taken, to: vault) ?? clean)"
    }

    /// text most hubs of a type share, such as an embedded table, for new hubs to start with. it has to be word
    /// for word the same in at least two, so notes written in one hub are never copied into another.
    func sharedHubBody(type: String, vault: URL) -> String {
        var counts: [String: Int] = [:]
        for url in NoteRename.vaultNotes(vault.appendingPathComponent(indexFolder)) {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let p = ObsidianNote.parse(text).properties.first(where: { $0.key == "type" }),
                  ObsidianNote.scalar(p.value) == type else { continue }
            let body = ObsidianNote.hubBody(text)
            if !body.isEmpty { counts[body, default: 0] += 1 }
        }
        return counts.filter { $0.value > 1 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
    }

    /// creates the hub notes these tags link to, when they are missing
    func createHubs(for tags: NoteTags, vault: URL) throws {
        let folder = vault.appendingPathComponent(indexFolder)
        for (names, type) in [(tags.genres, "Genre"), (tags.themes, "Theme")] {
            for name in names {
                let url = folder.appendingPathComponent(ObsidianNote.filename(name) + ".md")
                if FileManager.default.fileExists(atPath: url.path) { continue }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let body = sharedHubBody(type: type, vault: vault)
                try ObsidianNote.hubNote(name: name, type: type, body: body).write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}
