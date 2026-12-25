import SwiftUI
import WatchlistCore

// what's new

struct WhatsNewView: View {
    @Environment(PhoneModel.self) private var model
    @State private var showSettings = false
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) { content }
            .onAppear {
                // debug launch argument for screenshots, e.g. -openTitle tv-1396
                if path.isEmpty, let id = UserDefaults.standard.string(forKey: "openTitle") { path = [id] }
            }
    }

    @AppStorage("whatsNewTab") private var tab: PhoneWhatsNewTab = .episodes
    /// the streaming tab also lists movies that came out to rent or buy
    @AppStorage("whatsNewIncludeDigital") private var includeDigital = true

    private var content: some View {
        List {
            if !model.hasKey {
                Section {
                    Button("Add your TMDB key") { showSettings = true }
                } footer: {
                    Text("Episodes, posters and release dates come from TMDB. Your key syncs from your Mac through iCloud, or you can add it here.")
                }
            }
            Section {
                Picker("Show", selection: $tab) {
                    ForEach(PhoneWhatsNewTab.allCases) { t in
                        let n = count(t)
                        Text(n > 0 ? "\(t.rawValue) \(n)" : t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text(subtitle)
            }
            switch tab {
            case .episodes: episodes
            case .streaming: streaming
            case .soon: soon
            }
        }
        .navigationTitle("What's New")
        .navigationDestination(for: String.self) { id in TitleScreen(id: id) }
        .refreshable { await model.check() }
        .task { await model.loadRecent() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private var subtitle: String {
        switch tab {
        case .episodes: return "Aired in the last 30 days"
        case .streaming: return "Added to your services in the last 30 days"
        case .soon: return "Coming out in the next 30 days"
        }
    }

    private func count(_ t: PhoneWhatsNewTab) -> Int {
        switch t {
        case .episodes: return model.newEpisodes.count
        case .streaming: return streamingItems.count
        case .soon: return model.upcoming.count
        }
    }

    @ViewBuilder private var episodes: some View {
        Section {
            if model.newEpisodes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Theme.accent)
                    Text("You are all caught up").font(.headline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .listRowBackground(Color.clear)
            }
            ForEach(model.newEpisodes) { t in
                NavigationLink(value: t.id) {
                    TitleRow(title: t, detail: newDetail(t), badge: model.unwatched[t.id])
                }
            }
        }
    }

    @ViewBuilder private var streaming: some View {
        Section {
            Toggle("Include digital", isOn: $includeDigital)
                .tint(Theme.accent)
            if model.myServices.isEmpty {
                Text("Pick your streaming services in Screenbook on your Mac, under Settings. They sync here through iCloud.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if streamingItems.isEmpty {
                Text("Nothing new yet.").foregroundStyle(.secondary)
            }
            ForEach(streamingItems, id: \.id) { item in
                NavigationLink(value: item.title.id) {
                    TitleRow(title: model.title(item.title.id) ?? item.title, detail: item.detail)
                }
            }
        }
    }

    @ViewBuilder private var soon: some View {
        Section {
            if model.upcoming.isEmpty {
                Text("Nothing scheduled yet.").foregroundStyle(.secondary)
            }
            ForEach(model.upcoming, id: \.title.id) { item in
                NavigationLink(value: item.title.id) {
                    TitleRow(title: item.title, detail: upcomingDetail(item.title, item.date))
                }
            }
        }
    }

    /// arrivals on your services and, when included, movies out to rent or buy, newest first. what you
    /// are caught up on is left out, and a movie on a service is not listed again as digital.
    private var streamingItems: [(id: String, title: Title, detail: String, date: String)] {
        func caughtUp(_ t: Title) -> Bool {
            let live = model.title(t.id) ?? t
            return live.mediaType == .movie ? live.watchedOn != nil : (model.unwatched[live.id] ?? 0) == 0
        }
        let arrivals = model.recent.streaming.filter { !caughtUp($0.title) }
        var items = arrivals.map {
            (id: "s-" + $0.title.id, title: $0.title,
             detail: "On \(ListFormatter.localizedString(byJoining: $0.services)) since \(Dates.short($0.date))", date: $0.date)
        }
        if includeDigital {
            let onServices = Set(arrivals.map(\.title.id))
            items += model.recent.releases
                .filter { $0.label == "Digital" && !onServices.contains($0.title.id) && !caughtUp($0.title) }
                .map { (id: "d-" + $0.title.id, title: $0.title, detail: "Rent or buy since \(Dates.short($0.date))", date: $0.date) }
        }
        return items.sorted { $0.date > $1.date }
    }

    private func newDetail(_ t: Title) -> String {
        let n = model.unwatched[t.id] ?? 0
        var s = n == 1 ? "1 episode" : "\(n) episodes"
        if let d = t.lastAiredDate { s += " · latest " + Dates.short(d) }
        return s
    }

    private func upcomingDetail(_ t: Title, _ date: String) -> String {
        if t.mediaType == .tv, let next = t.nextAir { return "\(next.code) · \(Dates.short(date))" }
        return "Movie · \(Dates.short(date))"
    }
}

enum PhoneWhatsNewTab: String, CaseIterable, Identifiable {
    case episodes = "Episodes", streaming = "Streaming", soon = "Soon"
    var id: String { rawValue }
}

// to watch

struct ToWatchView: View {
    @Environment(PhoneModel.self) private var model
    @State private var type: MediaType?
    @State private var removing: Title?
    /// only titles streaming on your services, shared by all three tabs
    @AppStorage("toWatchOnServices") private var onlyServices = false
    // each tab keeps its own sort and direction
    @AppStorage("toWatchSort") private var sortAll: PhoneSort = .unwatched
    @AppStorage("toWatchSortMovies") private var sortMovies: PhoneSort = .added
    @AppStorage("toWatchSortTV") private var sortTV: PhoneSort = .unwatched
    @AppStorage("toWatchReversed") private var reversedAll = false
    @AppStorage("toWatchReversedMovies") private var reversedMovies = false
    @AppStorage("toWatchReversedTV") private var reversedTV = false

    private var filterOn: Bool { onlyServices && !model.myServices.isEmpty }

    var body: some View {
        let items = sorted(model.toWatch.filter {
            (type == nil || $0.mediaType == type) && (!filterOn || model.onServices[$0.id] != nil)
        })
        List {
            Picker("Type", selection: $type) {
                Text("All").tag(MediaType?.none)
                Text("TV").tag(MediaType?.some(.tv))
                Text("Movies").tag(MediaType?.some(.movie))
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            Section {
                Toggle("On my services", isOn: $onlyServices)
                    .tint(Theme.accent)
                    .disabled(model.myServices.isEmpty)
            } footer: {
                if model.myServices.isEmpty {
                    Text("Pick your streaming services in Screenbook on your Mac, under Settings. They sync here through iCloud.")
                }
            }

            Section {
                if !model.hasKey {
                    NeedsKeyNote()
                } else if items.isEmpty {
                    Text("Nothing to watch right now.").foregroundStyle(.secondary)
                }
                ForEach(items) { t in
                    NavigationLink(value: t.id) {
                        TitleRow(title: t, detail: detail(t), badge: model.unwatched[t.id])
                    }
                    // remove asks first, since it also clears watched episodes on every device
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = t }
                        if t.mediaType == .tv {
                            Button("Stop Watching", systemImage: "pause.circle") {
                                Task { await model.setStopped(t, true) }
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
        }
        .navigationTitle("To Watch")
        .navigationDestination(for: String.self) { id in TitleScreen(id: id) }
        .refreshable { await model.check() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: sortBinding) {
                        ForEach(PhoneSort.options(for: type)) { Text($0.label(for: type)).tag($0) }
                    }
                    Toggle("Reverse Order", isOn: reversedBinding)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .confirmationDialog("Remove \(removing?.title ?? "")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let t = removing { model.remove(t) }
                removing = nil
            }
        } message: {
            Text("This removes it and its watched episodes on all your devices.")
        }
    }

    private func detail(_ t: Title) -> String {
        if filterOn {
            let names = model.onServices[t.id] ?? []
            let on = names.isEmpty ? "On your services" : "On " + ListFormatter.localizedString(byJoining: names)
            return [t.year.map(String.init), on].compactMap { $0 }.joined(separator: " · ")
        }
        switch t.mediaType {
        case .tv:
            let n = model.unwatched[t.id] ?? 0
            return n == 1 ? "1 episode" : "\(n) episodes"
        case .movie:
            return ["Movie", t.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    // sorting

    /// the open tab's sort; one this tab does not offer falls back to its default
    private var sort: PhoneSort {
        let saved = type == nil ? sortAll : (type == .movie ? sortMovies : sortTV)
        return PhoneSort.options(for: type).contains(saved) ? saved : (type == .movie ? .added : .unwatched)
    }

    private var reversed: Bool { type == nil ? reversedAll : (type == .movie ? reversedMovies : reversedTV) }

    private var sortBinding: Binding<PhoneSort> {
        Binding(get: { sort }, set: { v in
            if type == nil { sortAll = v } else if type == .movie { sortMovies = v } else { sortTV = v }
        })
    }

    private var reversedBinding: Binding<Bool> {
        Binding(get: { reversed }, set: { v in
            if type == nil { reversedAll = v } else if type == .movie { reversedMovies = v } else { reversedTV = v }
        })
    }

    private func sorted(_ items: [Title]) -> [Title] {
        let byTitle: (Title, Title) -> Bool = { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var out: [Title]
        switch sort {
        case .unwatched: out = items  // the list arrives in this order
        case .added: out = items.sorted { $0.addedOn == $1.addedOn ? byTitle($0, $1) : $0.addedOn > $1.addedOn }
        case .title: out = items.sorted(by: byTitle)
        case .released:
            out = items.sorted { a, b in
                let da = released(a), db = released(b)
                return da == db ? byTitle(a, b) : da > db
            }
        }
        return reversed ? out.reversed() : out
    }

    private func released(_ t: Title) -> String { t.latestRelease(today: model.today) ?? "" }
}

/// how to watch is ordered, the same choices as on the mac
enum PhoneSort: String, CaseIterable, Identifiable {
    case unwatched = "Unwatched Episodes", added = "Date Added", title = "Title", released = "Release Date"
    var id: String { rawValue }

    /// unwatched episodes is for shows, so movies go without it
    static func options(for type: MediaType?) -> [PhoneSort] {
        type == .movie ? [.added, .title, .released] : allCases
    }

    func label(for type: MediaType?) -> String {
        switch self {
        case .unwatched: return "Unwatched"
        case .released: return type == .tv ? "Latest Episode" : rawValue
        default: return rawValue
        }
    }
}

// library

struct LibraryView: View {
    @Environment(PhoneModel.self) private var model
    @State private var status: PhoneStatus = .all
    @State private var type: MediaType?
    @State private var search = ""
    @AppStorage("librarySort") private var sort: LibrarySort = .title
    @AppStorage("libraryReversed") private var reversed = false

    var body: some View {
        let items = model.library(status, type: type, search: search, sort: sort, reversed: reversed)
        List {
            if !model.hasKey { NeedsKeyNote() }
            if items.isEmpty {
                Text(search.isEmpty ? "Nothing here." : "No matches.").foregroundStyle(.secondary)
            }
            ForEach(items) { t in
                NavigationLink(value: t.id) {
                    TitleRow(title: t, detail: detail(t))
                }
            }
        }
        .navigationTitle("Library")
        .navigationDestination(for: String.self) { id in TitleScreen(id: id) }
        .searchable(text: $search, prompt: "Filter")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach([LibrarySort.title, .watched, .added, .released]) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Reverse Order", isOn: $reversed)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Status", selection: $status) {
                        ForEach(PhoneStatus.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Type", selection: $type) {
                        Text("Movies and TV").tag(MediaType?.none)
                        Text("TV").tag(MediaType?.some(.tv))
                        Text("Movies").tag(MediaType?.some(.movie))
                    }
                } label: {
                    Label("Filter", systemImage: status == .all && type == nil
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
    }

    private func detail(_ t: Title) -> String {
        let kind = t.mediaType == .tv ? "TV" : "Movie"
        // sorted by a date, the row shows that date
        var last = model.status(t).rawValue
        if let d = model.sortDate(t, sort).map(Dates.short) {
            switch sort {
            case .watched: last = "Watched \(d)"
            case .added: last = "Added \(d)"
            default: last = d
            }
        }
        return [kind, t.year.map(String.init), last].compactMap { $0 }.joined(separator: " · ")
    }
}

// shown until a tmdb key is saved: titles sync from the mac, but episode data comes from tmdb

struct NeedsKeyNote: View {
    var body: some View {
        Text("Episodes and release dates need a TMDB key. It syncs from your Mac through iCloud, or add it in Settings, the gear on What's New.")
            .font(.subheadline).foregroundStyle(.secondary)
    }
}

// rows

struct TitleRow: View {
    let title: Title
    let detail: String
    /// unwatched episodes, shown as a badge on the poster's corner
    var badge: Int? = nil

    var body: some View {
        HStack(spacing: 12) {
            Poster(url: title.posterURL, width: 44)
                .overlay(alignment: .topLeading) {
                    if let n = badge, n > 0 {
                        Text("\(n)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Capsule().fill(Theme.accent))
                            .overlay(Capsule().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
                            .fixedSize()
                            .offset(x: -7, y: -6)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(title.title).font(.body.weight(.medium)).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct Poster: View {
    let url: URL?
    let width: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Rectangle().fill(.quaternary)
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: width / 10))
    }
}

enum Dates {
    static func date(_ day: String?) -> Date? {
        guard let day else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)
    }

    /// "Mar 4" this year, "Mar 4, 2027" otherwise
    static func short(_ day: String) -> String {
        guard let d = date(day) else { return day }
        let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        return d.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }
}
