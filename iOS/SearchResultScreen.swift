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
                } footer: {
                    Text("Data from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(result.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AddResultButton(result: result) }
            }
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

/// the add control for a search result, in the list and at the top of the preview page: a purple plus, a
/// spinner while adding, then a checkmark. a show asks whether to start from the beginning or mark what has
/// aired as watched.
struct AddResultButton: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    @State private var askShow = false
    @State private var adding = false

    var body: some View {
        if model.isTracked(result) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.title2)
        } else if adding {
            ProgressView()
        } else {
            Button {
                if result.kind == .tv { askShow = true } else { add(caughtUp: false) }
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.accent)
                    .accessibilityLabel("Add to Watchlist")
            }
            .buttonStyle(.borderless)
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
