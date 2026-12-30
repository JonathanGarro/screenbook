import SwiftUI
import WatchlistCore

// main window

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List {
                ForEach(SidebarItem.allCases) { item in
                    let on = model.selection == item
                    HStack(spacing: 0) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 20)
                            .padding(.trailing, 8)
                        Text(item.label)
                            .font(.system(size: 14, weight: .semibold))
                        Spacer(minLength: 4)
                        if let n = model.count(for: item) {
                            Text("\(n)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(on ? Theme.sidebarSelection : Color.clear))
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectSection(item) }
                    .listRowInsets(EdgeInsets(top: 1, leading: -6, bottom: 1, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom) { StatusFooter() }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            // a raised panel floating on the window, with the window color around it
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.panel)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.panelEdge))
                    .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                    .padding(8)
                    .ignoresSafeArea()
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 216)
        } content: {
            Group {
                if !model.hasKey {
                    NoKeyView()
                } else if model.selection == .whatsNew {
                    WhatsNewList()
                } else if model.selection == .library {
                    LibraryList()
                } else if model.selection == .reviews {
                    ReviewsList()
                } else if model.selection == .insights {
                    if model.insightMode == .taste { TasteTitles() } else { InsightsTable() }
                } else if model.selection == .chat {
                    ChatSidebar()
                } else {
                    ToWatchList()
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 360)
        } detail: {
            Group {
                if model.selection == .insights {
                    InsightsView()
                } else if model.selection == .chat {
                    ChatView()
                } else if model.selection == .whatsNew && model.selectedTitleID == nil {
                    CalendarView()
                } else if let t = model.title(model.selectedTitleID) {
                    TitleDetailView(title: t)
                        .id(t.id)
                } else if model.selection == .library, let e = model.libraryEntry(model.selectedTitleID) {
                    if let note = e.note {
                        UnlinkedNoteView(note: note)
                            .id(e.id)
                    } else {
                        HistoryDetailView(entry: e)
                            .id(e.id)
                    }
                } else {
                    ContentUnavailableView("Nothing Selected", systemImage: "film.stack",
                                           description: Text("Pick a title to see dates, episodes, and where to watch."))
                }
            }
            .toolbar {
                // on the detail column, so the buttons sit at its top right
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.selection == .whatsNew && model.selectedTitleID != nil {
                        Button {
                            model.selectedTitleID = nil
                        } label: {
                            Label("Calendar", systemImage: "calendar")
                        }
                        .help("Back to the calendar")
                    }

                }
                // its own item, drawn as a purple square rather than a plain toolbar icon
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(model.hasKey ? Theme.accent : Color.secondary.opacity(0.4)))
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Search TMDB and add a title")
                    .accessibilityLabel("Add")
                    .disabled(!model.hasKey)
                }
            }
        }
        .task {
            model.openWindowAction = openWindow
            await model.checkOnLaunchIfNeeded()
        }
        .tint(Theme.accent)
        // the toolbar uses the window's own background instead of a lighter strip
        .toolbarBackground(.hidden, for: .windowToolbar)
        // no app name over the middle pane, where it said nothing new. the title is left empty rather than
        // hidden: hiding it moves the toolbar's buttons from the top right to over the middle column.
        .navigationTitle("")
        .sheet(isPresented: $model.showingAdd) {
            AddTitleSheet()
        }
        .sheet(item: $model.editingReview) { r in
            ReviewEditor(review: r)
        }
        .sheet(isPresented: $model.showingImport) {
            ImportSheet()
        }
        .sheet(isPresented: $model.showingFillRatings) {
            FillRatingsSheet()
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

// footer

struct StatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // when the last check ran, with the button for checking every title now beside it
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if model.isChecking {
                        Text(model.progressText)
                            .lineLimit(2)
                    } else if let r = model.report {
                        Text("Last checked \(r.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Not checked yet")
                    }
                    Text("Data: TMDB")
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if model.isChecking {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 30, height: 30)
                } else {
                    SquircleButton(systemImage: "arrow.clockwise", help: "Check every title on TMDB now (Cmd+R)") {
                        Task { await model.check() }
                    }
                    .disabled(!model.hasKey)
                }
            }
            SettingsLink {
                HStack(spacing: 0) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 20)
                        .padding(.trailing, 8)
                    Text("Settings")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .help("Settings (Cmd+,)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}

// empty state

struct NoKeyView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Add Your TMDB Key", systemImage: "key")
        } description: {
            Text("Screenbook needs a free TMDB API key or read access token. Get one at themoviedb.org under Settings, API, then paste it in Settings here.")
        } actions: {
            SettingsLink {
                Text("Open Settings")
            }
        }
    }
}

// title list

struct TitleList: View {
    @Environment(AppModel.self) private var model
    let items: [Title]
    /// replaces a row's usual subtitle when given
    var detail: ((Title) -> String?)? = nil

    var body: some View {
        @Bindable var model = model
        if items.isEmpty {
            ContentUnavailableView {
                Label("Nothing Here", systemImage: "tray")
            } description: {
                Text(model.titles.isEmpty ? "Add a movie or show to start tracking it." : "No titles match this view.")
            } actions: {
                if model.titles.isEmpty {
                    Button("Add Title") { model.showingAdd = true }
                }
            }
        } else {
            RowStack(ids: items.map(\.id), selection: $model.selectedTitleID) {
                ForEach(items) { t in
                    TitleRow(title: t, detail: detail?(t))
                        .selectableRow(t.id, selection: $model.selectedTitleID)
                        .contextMenu {
                            Button("Refresh") { Task { await model.refresh(t) } }
                            if t.isStopped {
                                Button("Resume Watching") { Task { await model.setStopped(t, false) } }
                            } else {
                                Button(t.mediaType == .tv ? "Stop Watching" : "Stop Tracking") { Task { await model.setStopped(t, true) } }
                            }
                            if let url = t.tmdbURL {
                                Link("Open on TMDB", destination: url)
                            }
                            Divider()
                            Button("Remove", role: .destructive) { model.remove(t) }
                        }
                }
            }
        }
    }
}

struct TitleRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.rowSelected) private var selected
    let title: Title
    var detail: String? = nil
    /// your latest rating, shown at the trailing edge when present
    var rating: Double? = nil

    var body: some View {
        HStack(spacing: 10) {
            // unwatched episodes as a badge on the poster's corner, apart from the type tag on the right
            Poster(url: title.posterURL, width: 36)
                .overlay(alignment: .topLeading) {
                    if let n = model.unwatched[title.id], n > 0 {
                        CountBadge(count: n)
                            .fixedSize()
                            .offset(x: -7, y: -6)
                            .help("\(n) aired episodes unwatched")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(title.title).font(.headline).lineLimit(2)
                Text([title.year.map(String.init), detail ?? subtitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            RowTrailing(type: title.mediaType, rating: rating)
        }
    }

    private var subtitle: String {
        let today = model.today
        if let stopped = title.stoppedOn {
            return "Stopped \(DateText.pretty(stopped))"
        }
        switch title.mediaType {
        case .movie:
            if let w = title.watchedOn { return "Watched \(DateText.pretty(w))" }
            if let d = title.regionReleaseDate, d > today { return "Releases \(DateText.pretty(d))" }
            if let d = title.digitalReleaseDate, d > today { return "Digital \(DateText.pretty(d))" }
            if let d = title.regionReleaseDate { return "Released \(DateText.pretty(d))" }
            return "No date yet"
        case .tv:
            if title.allAvailable {
                return "All episodes out"
            }
            if let d = title.nextAirDate {
                return "\(title.nextAir?.code ?? "Next") on \(DateText.pretty(d))"
            }
            return title.status ?? "No upcoming episode"
        }
    }
}

/// the right side of a title row: your rating above a tv or movie pill
struct RowTrailing: View {
    @Environment(\.rowSelected) private var selected
    let type: MediaType
    var rating: Double?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let rating {
                Text(myLabel(rating)).font(.caption).foregroundStyle(selected ? Color.white : .yellow)
            }
            Text(type == .tv ? "TV" : "Movie")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(selected ? Color.white : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(selected ? Color.white.opacity(0.2) : Color.secondary.opacity(0.15)))
        }
        .fixedSize()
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
                .overlay(Image(systemName: "film").foregroundStyle(.tertiary))
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: width > 60 ? 8 : 4))
    }
}

// what's new

struct WhatsNewList: View {
    @Environment(AppModel.self) private var model
    /// the services tab also lists movies that came out to rent or buy
    @AppStorage("whatsNewIncludeDigital") private var includeDigital = true

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            // count pills on the tabs when the column is wide enough, plain names when it is narrow
            TabStrip(selection: $model.whatsNewTab, items: WhatsNewTab.allCases.map { tab in
                let n = count(tab)
                return TabItem(value: tab, label: tab.rawValue, count: n > 0 ? n : nil, help: tab.help)
            })
            // a short top inset lines the tabs up with the sidebar's first item and the calendar heading
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 10)
            // what the tab lists, with the digital switch beside it on streaming
            HStack(alignment: .center, spacing: 8) {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.whatsNewTab == .services {
                    Toggle(isOn: $includeDigital) {
                        Text("Include digital").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(Theme.accent)
                    .help("Also list movies that came out to rent or buy in the last 30 days")
                }
            }
            // lines the text up with the row text below: the stack's 10 point margin plus a row's 10 point inset
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            if model.whatsNewTab == .episodes && newEpisodes.isEmpty {
                // nothing left to watch: a check in the middle of the pane rather than a line at the top
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Theme.accent)
                    Text("You are all caught up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RowStack(selection: $model.selectedTitleID) {
                    switch model.whatsNewTab {
                    case .episodes: episodes
                    case .services: services
                    case .upcoming: upcoming
                    }
                }
            }
        }
        .task(id: model.titles.count) { await model.loadCalendar() }
    }

    private var subtitle: String {
        switch model.whatsNewTab {
        case .episodes: return "Aired in the last 30 days"
        case .services: return "Added to your services in the last 30 days"
        case .upcoming: return "Coming out in the next 30 days"
        }
    }

    // what you are caught up on drops out: shows with nothing unwatched, and movies you have watched.
    // these read the live state, so marking the last episode watched takes a show off at once.
    private var newEpisodes: [RecentEpisodes] { model.newEpisodes }

    private var newOnServices: [RecentStreaming] {
        model.recent.streaming.filter { !caughtUp(current($0.title)) }
    }

    /// movies out to rent or buy, leaving out any already listed as arriving on a service
    private var newDigital: [RecentRelease] {
        guard includeDigital else { return [] }
        let streaming = Set(newOnServices.map(\.title.id))
        return model.recent.releases.filter {
            $0.label == "Digital" && !streaming.contains($0.title.id) && !caughtUp(current($0.title))
        }
    }

    /// the services tab: arrivals on your services and, when included, digital releases, newest first
    private var serviceItems: [ServiceItem] {
        (newOnServices.map(ServiceItem.streaming) + newDigital.map(ServiceItem.digital))
            .sorted { $0.date > $1.date }
    }

    private func caughtUp(_ t: Title) -> Bool {
        switch t.mediaType {
        case .movie: return t.watchedOn != nil
        case .tv: return (model.unwatched[t.id] ?? 0) == 0
        }
    }

    private func count(_ tab: WhatsNewTab) -> Int {
        switch tab {
        case .episodes: return newEpisodes.count
        case .services: return serviceItems.count
        case .upcoming: return model.calendarEvents.count
        }
    }

    @ViewBuilder private var episodes: some View {
        @Bindable var model = model
        ForEach(newEpisodes, id: \.title.id) { u in
            TitleRow(title: current(u.title), detail: episodeDetail(u))
                .selectableRow(u.title.id, selection: $model.selectedTitleID)
        }
    }

    @ViewBuilder private var services: some View {
        @Bindable var model = model
        if model.config.myServices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pick your streaming services to see what arrives on them.").foregroundStyle(.secondary)
                SettingsLink { Text("Open Settings...") }
            }
            .whatsNewNote()
        } else if serviceItems.isEmpty {
            Text("Nothing new yet")
                .foregroundStyle(.secondary).whatsNewNote()
        }
        ForEach(serviceItems) { item in
            switch item {
            case .streaming(let u):
                TitleRow(title: current(u.title),
                         detail: "On \(ListFormatter.localizedString(byJoining: u.services)) since \(shortDay(u.date))")
                    .selectableRow(u.title.id, selection: $model.selectedTitleID)
            case .digital(let r):
                TitleRow(title: current(r.title), detail: "Rent or buy since \(shortDay(r.date))")
                    .selectableRow(r.title.id, selection: $model.selectedTitleID)
            }
        }
    }

    @ViewBuilder private var upcoming: some View {
        @Bindable var model = model
        if model.calendarEvents.isEmpty {
            Text(model.calendarLoading ? "Loading..." : "Nothing scheduled yet").foregroundStyle(.secondary).whatsNewNote()
        }
        ForEach(model.calendarEvents) { e in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(shortDay(e.date)).font(.caption.bold())
                    Text(weekday(e.date)).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 44, alignment: .leading)
                Circle().fill(CalendarColors.color(e.mediaType)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).lineLimit(1)
                    Text(e.episodeName.map { "\(e.label), \($0)" } ?? e.label)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .selectableRow(e.titleId, selection: $model.selectedTitleID)
        }
    }

    /// "S02E10 · Nov 22" for one episode, "3 episodes · latest Nov 22" for more
    private func episodeDetail(_ u: RecentEpisodes) -> String {
        if u.episodes.count == 1 { return "\(u.episodes[0].code) \u{00B7} \(shortDay(u.latest))" }
        return "\(u.episodes.count) episodes \u{00B7} latest \(shortDay(u.latest))"
    }

    /// prefer the live row so badges reflect episodes watched since the check
    private func current(_ t: Title) -> Title {
        model.title(t.id) ?? t
    }
}

/// a row in what's new's services tab
private enum ServiceItem: Identifiable {
    case streaming(RecentStreaming)
    case digital(RecentRelease)

    var id: String {
        switch self {
        case .streaming(let u): return "s-" + u.title.id
        case .digital(let r): return "d-" + r.title.id
        }
    }

    var date: String {
        switch self {
        case .streaming(let u): return u.date
        case .digital(let r): return r.date
        }
    }
}

private extension View {
    /// an empty or setup note in what's new, inset like a row's text
    func whatsNewNote() -> some View {
        padding(.horizontal, 10).padding(.vertical, 8)
    }
}

// to watch, with a type filter

/// how the to watch list is ordered; each has a natural direction that Reverse Order flips
enum ToWatchSort: String, CaseIterable, Identifiable {
    case unwatched = "Unwatched Episodes", added = "Date Added", title = "Title", released = "Release Date"
    var id: String { rawValue }

    /// the sorts that mean something for a tab: unwatched episodes is for shows, so movies go without it
    static func options(for type: LibraryType) -> [ToWatchSort] {
        type == .movies ? [.added, .title, .released] : allCases
    }

    /// each tab's sort until you pick another
    static func defaultSort(for type: LibraryType) -> ToWatchSort {
        type == .movies ? .added : .unwatched
    }

    /// the name shown in the sort menu, short enough to share a line with the services switch. the raw
    /// value stays as it was, since it is what is saved.
    func label(for type: LibraryType) -> String {
        switch self {
        case .unwatched: return "Unwatched"
        case .released: return type == .tv ? "Latest Episode" : rawValue
        default: return rawValue
        }
    }

    func help(for type: LibraryType) -> String {
        switch self {
        case .unwatched:
            return type == .tv ? "Most unwatched episodes first" : "Shows with the most unwatched episodes first, then movies"
        case .added: return "Newest additions first"
        case .title: return "A to Z"
        case .released:
            switch type {
            case .movies: return "Most recently released first"
            case .tv: return "Most recent episode first"
            case .all: return "Most recently released first: a movie's release date, a show's latest episode"
            }
        }
    }
}

struct ToWatchList: View {
    @Environment(AppModel.self) private var model
    // each tab keeps its own sort and direction
    @AppStorage("toWatchSort") private var sortAll: ToWatchSort = .unwatched
    @AppStorage("toWatchSortMovies") private var sortMovies: ToWatchSort = ToWatchSort.defaultSort(for: .movies)
    @AppStorage("toWatchSortTV") private var sortTV: ToWatchSort = ToWatchSort.defaultSort(for: .tv)
    @AppStorage("toWatchReversed") private var reversedAll = false
    @AppStorage("toWatchReversedMovies") private var reversedMovies = false
    @AppStorage("toWatchReversedTV") private var reversedTV = false
    /// only titles streaming on your services, shared by all three tabs
    @AppStorage("toWatchOnServices") private var onlyServices = false
    @State private var search = ""

    var body: some View {
        @Bindable var model = model
        // the services filter applies before the tabs, so their counts match what is listed
        let all = model.items(for: .unwatched).filter { !servicesFilterOn || model.onServices[$0.id] != nil }
        let q = search.trimmingCharacters(in: .whitespaces)
        let items = sorted(all.filter { t in
            let typeMatch: Bool
            switch model.toWatchType {
            case .all: typeMatch = true
            case .movies: typeMatch = t.mediaType == .movie
            case .tv: typeMatch = t.mediaType == .tv
            }
            return typeMatch && (q.isEmpty || t.title.localizedCaseInsensitiveContains(q))
        })
        VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("Sort").foregroundStyle(.secondary)
                Menu {
                    Picker("Sort By", selection: sortBinding) {
                        ForEach(ToWatchSort.options(for: tab)) { Text($0.label(for: tab)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Reverse Order", isOn: reversedBinding)
                } label: {
                    // a plain label, so the value uses the same font as "Sort"
                    HStack(spacing: 3) {
                        Text(sort.label(for: tab) + (reversed ? " (reversed)" : ""))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(Theme.accent)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(sort.help(for: tab))
                Spacer()
                Toggle(isOn: $onlyServices) {
                    Text("On my services").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.accent)
                .disabled(model.config.myServices.isEmpty)
                .help(model.config.myServices.isEmpty
                      ? "Pick your streaming services in Settings to use this"
                      : "Only titles streaming on your services, as of the last check")
            }
            .font(.system(size: 12, weight: .semibold))
            TabStrip(selection: $model.toWatchType, items: LibraryType.allCases.map { type in
                let n = type == .all ? all.count : all.filter { (type == .movies) == ($0.mediaType == .movie) }.count
                return TabItem(value: type, label: type.rawValue, count: n > 0 ? n : nil)
            })
            SearchField(prompt: "Search To Watch", text: $search)
        }
        .padding(10)
        if items.isEmpty && !q.isEmpty {
            noMatches(q).frame(maxHeight: .infinity)
        } else {
            TitleList(items: items, detail: servicesFilterOn ? serviceDetail : nil)
        }
        }
    }

    private var tab: LibraryType { model.toWatchType }

    /// a search that found nothing here. when the services switch or the open tab is what hides a match, it says
    /// so and offers to look through all of to watch.
    @ViewBuilder
    private func noMatches(_ q: String) -> some View {
        let hidden = model.items(for: .unwatched).filter { $0.title.localizedCaseInsensitiveContains(q) }
        let inTab = hidden.filter { tab == .all || (tab == .movies) == ($0.mediaType == .movie) }
        if hidden.isEmpty {
            ContentUnavailableView.search(text: q)
        } else {
            // a match in this tab can only be hidden by the switch; otherwise the match is in the other tab
            let found = inTab.isEmpty ? hidden : inTab
            ContentUnavailableView {
                Label(inTab.isEmpty ? "Not in \(tab.rawValue)" : "Not on Your Services", systemImage: "magnifyingglass")
            } description: {
                Text(found.count == 1 ? "\(found[0].title) is in To Watch." : "\(found.count) matches are in To Watch.")
            } actions: {
                Button("Search All of To Watch") {
                    if inTab.isEmpty { model.toWatchType = .all }
                    // the switch stays on when it is not what hides the match
                    if !found.contains(where: { model.onServices[$0.id] != nil }) { onlyServices = false }
                }
            }
        }
    }

    private var servicesFilterOn: Bool { onlyServices && !model.config.myServices.isEmpty }

    /// "2024 · On Netflix" in place of the usual subtitle while filtering by service
    private func serviceDetail(_ t: Title) -> String? {
        let names = model.onServices[t.id] ?? []
        return names.isEmpty ? "On your services" : "On " + ListFormatter.localizedString(byJoining: names)
    }

    /// the open tab's sort; one saved for another tab that this one does not offer falls back to its default
    private var sort: ToWatchSort {
        let saved: ToWatchSort
        switch tab {
        case .all: saved = sortAll
        case .movies: saved = sortMovies
        case .tv: saved = sortTV
        }
        return ToWatchSort.options(for: tab).contains(saved) ? saved : ToWatchSort.defaultSort(for: tab)
    }

    private var reversed: Bool {
        switch tab {
        case .all: return reversedAll
        case .movies: return reversedMovies
        case .tv: return reversedTV
        }
    }

    private var sortBinding: Binding<ToWatchSort> {
        Binding(get: { sort }, set: { value in
            switch tab {
            case .all: sortAll = value
            case .movies: sortMovies = value
            case .tv: sortTV = value
            }
        })
    }

    private var reversedBinding: Binding<Bool> {
        Binding(get: { reversed }, set: { value in
            switch tab {
            case .all: reversedAll = value
            case .movies: reversedMovies = value
            case .tv: reversedTV = value
            }
        })
    }

    private func sorted(_ items: [Title]) -> [Title] {
        let byTitle: (Title, Title) -> Bool = { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var out: [Title]
        switch sort {
        case .unwatched:
            // the list arrives in this order already
            out = items
        case .added:
            out = items.sorted { $0.addedOn == $1.addedOn ? byTitle($0, $1) : $0.addedOn > $1.addedOn }
        case .title:
            out = items.sorted(by: byTitle)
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
