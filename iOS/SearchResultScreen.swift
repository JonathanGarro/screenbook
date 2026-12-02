import SwiftUI
import WatchlistCore

// a search result: the usual title page once it is on the watchlist, otherwise a preview from tmdb with an add button

struct SearchResultScreen: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    @State private var details: TitlePreview?

    var body: some View {
        if let kind = result.kind, model.title("\(kind.rawValue)-\(result.id)") != nil {
            TitleScreen(id: "\(kind.rawValue)-\(result.id)")
        } else {
            List {
                header
                if let d = details, !d.facts.isEmpty {
                    Section {
                        ForEach(d.facts, id: \.label) { f in LabeledContent(f.label, value: f.value) }
                    }
                }
                Section {
                    AddResultButton(result: result, label: true)
                } footer: {
                    Text("Data from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(result.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: result.id) { details = await model.preview(result) }
        }
    }

    private var header: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Poster(url: result.posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w342\($0)") }, width: 96)
                VStack(alignment: .leading, spacing: 6) {
                    Text(result.displayTitle).font(.title3.bold())
                    Text(meta).font(.subheadline).foregroundStyle(.secondary)
                    if let genres = details?.genres, !genres.isEmpty {
                        Text(genres.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let overview = details?.overview ?? result.overview, !overview.isEmpty {
                Text(overview).font(.callout)
            }
        }
    }

    private var meta: String {
        [result.kind == .tv ? "TV" : "Movie", result.year.map(String.init), details?.status]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// the add control for a search result: a plus icon in the list, or a labeled button on the preview page.
/// a show asks whether to start from the beginning or mark what has aired as watched.
struct AddResultButton: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    var label = false
    @State private var askShow = false
    @State private var adding = false

    var body: some View {
        if model.isTracked(result) {
            if label {
                Label("On Your Watchlist", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.title2)
            }
        } else {
            Button {
                if result.kind == .tv { askShow = true } else { add(caughtUp: false) }
            } label: {
                if label {
                    Label(adding ? "Adding..." : "Add to Watchlist", systemImage: "plus.circle.fill")
                } else {
                    Image(systemName: "plus.circle.fill").font(.title2)
                }
            }
            .buttonStyle(.borderless)
            .disabled(adding)
            .confirmationDialog(result.displayTitle, isPresented: $askShow, titleVisibility: .visible) {
                Button("Start from the Beginning") { add(caughtUp: false) }
                Button("I'm Caught Up") { add(caughtUp: true) }
            } message: {
                Text("Caught up marks every episode that has aired as watched.")
            }
        }
    }

    private func add(caughtUp: Bool) {
        adding = true
        Task {
            await model.add(result, caughtUp: caughtUp)
            adding = false
        }
    }
}

/// what the preview page shows beyond the search result itself
struct TitlePreview: Sendable {
    struct Fact: Sendable { let label: String; let value: String }
    var status: String?
    var overview: String?
    var genres: [String] = []
    var facts: [Fact] = []
}
