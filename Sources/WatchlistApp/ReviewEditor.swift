import SwiftUI
import WatchlistCore

// editor

struct ReviewEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var review: Review
    /// the last saved, sent, or synced version, to tell whether there are pending edits
    @State private var baseline: Review?
    @State private var sending = false
    @State private var sentURL: URL?
    @State private var conflict: ReviewError?
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var external: ExternalRatings?
    @State private var syncState: ReviewSyncState = .inSync
    @State private var pulledFromNote = false
    @State private var loadedExternal = false
    /// genres and themes: what the note has, what is chosen here, and the choices as last saved
    @State private var tagContext: TagContext?
    @State private var tags = NoteTags()
    @State private var savedTags = NoteTags()
    @State private var suggestions: TagSuggestions?
    /// notes the review text could link to
    @State private var titleTargets: [TitleTarget] = []

    private var finishedBinding: Binding<Date> {
        Binding(
            get: { Self.date(review.finishedOn) ?? Date() },
            set: { review.finishedOn = DateText.day($0) }
        )
    }

    private var seriesIndexText: Binding<String> {
        Binding(
            get: { review.seriesIndex.map(String.init) ?? "" },
            set: { review.seriesIndex = Int($0.trimmingCharacters(in: .whitespaces)) }
        )
    }

    private var connectedText: Binding<String> {
        Binding(get: { review.connectedTo ?? "" }, set: { review.connectedTo = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(review.mediaType == .movie ? "Movie Review" : "Season \(review.season) Review").font(.title2.bold())
                Spacer()
                statusBadge
            }

            syncBanner

            Form {
                TextField("Note title", text: $review.noteTitle)
                LabeledContent("Rating") {
                    HStack(spacing: 12) {
                        StarPicker(rating: $review.rating)
                        Text(review.rating.map(ObsidianNote.number) ?? "Not rated")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        if review.rating != nil {
                            Button("Clear") { review.rating = nil }
                                .buttonStyle(.link)
                        }
                    }
                }
                if review.mediaType == .movie {
                    LabeledContent("Ratings") { externalStrip }
                }
                DatePicker("Finished on", selection: finishedBinding, displayedComponents: .date)
                Toggle("Rewatch", isOn: $review.rewatch)
                TextField("Connected to", text: connectedText, prompt: Text(review.mediaType == .movie ? "Series, e.g. James Bond" : "Show index note"))
                if review.mediaType == .movie {
                    TextField("Series index", text: seriesIndexText, prompt: Text("Optional number"))
                }
                if let context = tagContext { tagFields(context) }
            }
            .formStyle(.columns)

            Text("Review").font(.headline)
            TitleLinkBar(text: $review.body, targets: titleTargets, excluding: WatchlistService.ownTitles(review))
            TextEditor(text: $review.body)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .frame(minHeight: 140)

            Text("Saves to \(ObsidianNote.relativePath(review, config: model.config))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if review.isSent {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(sentURL == nil ? "In Obsidian" : "Sent to Obsidian")
                    Button("Open in Obsidian") { open() }
                        .buttonStyle(.link)
                    Button("Locate Note...") { locate() }
                        .buttonStyle(.link)
                        .help("Link this review to a note in the vault, for notes sent before Screenbook tracked IDs")
                }
                .font(.callout)
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            HStack {
                if model.hasSavedReview(review) {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                if justSent && !hasEdits {
                    // nothing left to do after a successful send; one clear way out
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(hasEdits ? "Cancel" : "Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save Draft") {
                        model.saveReview(withTags)
                        dismiss()
                    }
                    .disabled(!hasEdits && model.hasSavedReview(review))
                    Button(sending ? "Sending..." : (review.isSent ? "Update in Obsidian" : "Send to Obsidian")) {
                        Task { await send(overwrite: false) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending || review.noteTitle.trimmingCharacters(in: .whitespaces).isEmpty
                              || (review.isSent && !hasEdits && !review.localEdits))
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 760)
        .task {
            if baseline == nil && model.hasSavedReview(review) { baseline = review }
            if review.isSent {
                let before = review
                let (synced, state) = await model.syncOne(review)
                syncState = state
                if synced != before {
                    review = synced
                    baseline = synced
                    pulledFromNote = state == .inSync
                }
            }
            titleTargets = await model.titleTargets()
            await loadTags()
            if review.mediaType == .movie && model.hasOMDbKey && !loadedExternal {
                external = await model.externalRatings(review)
                loadedExternal = true
            }
        }
        .confirmationDialog(conflictTitle, isPresented: Binding(get: { conflict != nil }, set: { if !$0 { conflict = nil } })) {
            Button("Replace Note", role: .destructive) { Task { await send(overwrite: true) } }
            Button("Cancel", role: .cancel) { conflict = nil }
        } message: {
            Text(conflict?.localizedDescription ?? "")
        }
        .confirmationDialog("Delete this review?", isPresented: $confirmDelete) {
            Button("Delete Review", role: .destructive) {
                model.deleteReview(review)
                dismiss()
            }
        } message: {
            Text(review.isSent ? "This removes it from Screenbook only. The note in Obsidian stays." : "The draft will be lost.")
        }
    }

    @ViewBuilder
    private var syncBanner: some View {
        switch syncState {
        case .conflict:
            banner("This review was edited in Obsidian, and it also has unsent edits here.", color: .orange) {
                Button("Use Obsidian Version") {
                    Task {
                        let (synced, state) = await model.syncOne(review, force: true)
                        review = synced
                        baseline = synced
                        syncState = state
                        pulledFromNote = true
                        await loadTags()
                    }
                }
                Button("Keep Mine") { syncState = .inSync }
            }
        case .missing:
            banner("The note for this review is not in your vault. It may have been deleted.", color: .red) {
                Button("Locate Note...") { locate() }
                Button("Remove from Screenbook", role: .destructive) { confirmDelete = true }
            }
        case .inSync:
            if pulledFromNote {
                banner("Updated from your edits in Obsidian.", color: .green) {
                    Button("OK") { pulledFromNote = false }
                }
            }
        }
    }

    private func banner<Buttons: View>(_ text: String, color: Color, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 10) {
            Image(systemName: color == .green ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            buttons()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.12)))
    }

    @ViewBuilder
    private var externalStrip: some View {
        if !model.hasOMDbKey {
            Text("Add an OMDb key in Settings to show IMDb, Metascore, and Rotten Tomatoes.")
                .font(.caption).foregroundStyle(.secondary)
        } else if !loadedExternal {
            ProgressView().controlSize(.small)
        } else if let e = external {
            HStack(spacing: 14) {
                if let v = e.imdbRating { Text("IMDb \(v)") }
                if let v = e.metascore { Text("Metascore \(v)") }
                if let v = e.rottenTomatoes { Text("RT \(v)") }
                if let d = ObsidianNote.ratingDelta(rating: review.rating, rottenTomatoes: e.rottenTomatoes) {
                    Text("Your delta \(d > 0 ? "+" : "")\(d)")
                        .foregroundStyle(d >= 0 ? Color.green : Color.orange)
                        .help("Your rating x 20 minus the Rotten Tomatoes score")
                }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
        } else {
            Text("Not found on OMDb").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func tagFields(_ context: TagContext) -> some View {
        // tmdb's genres are only offered while the note has none; after that the note's own are the answer
        let offerGenres = context.current.genres.isEmpty
        LabeledContent("Genres") {
            TagField(kind: "Genre", names: $tags.genres, known: context.known.genres,
                     suggested: offerGenres ? suggestions?.genres ?? [] : [],
                     choices: offerGenres ? suggestions?.choices ?? [] : [], problem: model.newTagProblem)
        }
        LabeledContent("Themes") {
            VStack(alignment: .leading, spacing: 4) {
                TagField(kind: "Theme", names: $tags.themes, known: context.known.themes,
                         suggested: suggestions?.themes ?? [], problem: model.newTagProblem)
                if context.onShowNote {
                    Text("Genres and themes are saved on the show's note, for every season.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// reads the note's genres and themes, puts unsent choices on top, and fills a new review's genres from tmdb
    private func loadTags() async {
        guard let context = await model.tagContext(review) else { return }
        tags = review.tagEdits?.applied(to: context.current) ?? context.current
        savedTags = tags
        tagContext = context
        if suggestions == nil { suggestions = await model.tagSuggestions(review, themes: context.known.themes) }
        if !review.isSent, review.tagEdits == nil, context.current.genres.isEmpty, tags.genres.isEmpty,
           let found = suggestions?.genres {
            tags.genres = found
            savedTags.genres = found
        }
    }

    /// the review with its genre and theme choices, ready to save or send
    private var withTags: Review {
        guard let context = tagContext else { return review }
        var r = review
        r.tagEdits = tags == context.current ? nil : TagEdits(base: context.current, mine: tags)
        return r
    }

    private var justSent: Bool { sentURL != nil }

    /// true when the fields differ from the last saved, sent, or synced version
    private var hasEdits: Bool {
        guard let b = baseline else { return true }
        return b.noteTitle != review.noteTitle || b.rating != review.rating || b.finishedOn != review.finishedOn
            || b.body != review.body || b.rewatch != review.rewatch || (b.connectedTo ?? "") != (review.connectedTo ?? "")
            || b.seriesIndex != review.seriesIndex || tags != savedTags
    }

    private var conflictTitle: String {
        if case .noteExists(_, let edited) = conflict, edited { return "Note changed in Obsidian" }
        return "Note already exists"
    }

    @ViewBuilder
    private var statusBadge: some View {
        let text = review.isSent ? "In Obsidian" : (model.hasSavedReview(review) ? "Draft" : "New")
        Text(text)
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(review.isSent ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15)))
    }

    private func open() {
        error = nil
        do {
            review = try model.openInObsidian(review)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.allowsMultipleSelection = false
        panel.prompt = "Link Note"
        panel.message = "Choose the Obsidian note for this review"
        if let vault = ObsidianVault.resolve(model.config) {
            let folder = review.mediaType == .movie ? model.config.obsidianFilmFolder : model.config.obsidianTVFolder
            panel.directoryURL = vault.appendingPathComponent(folder)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        error = nil
        do {
            review = try model.relinkNote(review, file: url)
            baseline = review
            syncState = .inSync
            Task { await loadTags() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func send(overwrite: Bool) async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            let result = try await model.sendReview(withTags, overwrite: overwrite)
            review = result.review
            baseline = result.review
            await loadTags()
            sentURL = result.url
        } catch let e as ReviewError {
            if case .noteExists = e { conflict = e } else { error = e.localizedDescription }
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func date(_ day: String?) -> Date? {
        guard let day else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)
    }
}

// stars

/// five stars with half-star precision. click or drag: the left half of a star gives a half star.
struct StarPicker: View {
    @Binding var rating: Double?
    var size: CGFloat = 24
    var spacing: CGFloat = 4

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: spacing) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: symbol(i))
                        .font(.system(size: size))
                        .frame(width: size, height: size)
                        .foregroundStyle(Color.yellow)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { rating = value(at: $0.location.x) })
            .help("Click the left half of a star for a half star, or drag")

            Stepper("Rating", value: Binding(
                get: { rating ?? 0 },
                set: { rating = $0 <= 0 ? nil : min(5, $0) }
            ), in: 0...5, step: 0.5)
            .labelsHidden()
            .help("Adjust by half a star")
        }
    }

    /// maps a horizontal position to a rating in half-star steps
    private func value(at x: CGFloat) -> Double {
        let unit = size + spacing
        let index = max(0, min(4, Int(floor(x / unit))))
        let within = x - CGFloat(index) * unit
        let half: Double = within < size / 2 ? 0.5 : 1
        return Double(index) + half
    }

    private func symbol(_ i: Int) -> String {
        let r = rating ?? 0
        if r >= Double(i) { return "star.fill" }
        if r >= Double(i) - 0.5 { return "star.leadinghalf.filled" }
        return "star"
    }
}

/// read-only stars for lists
struct StarsLabel: View {
    let rating: Double?

    var body: some View {
        if let rating {
            Text(ObsidianNote.stars(rating).isEmpty ? "0" : ObsidianNote.stars(rating))
                .foregroundStyle(.yellow)
        } else {
            Text("Unrated").foregroundStyle(.secondary)
        }
    }
}

// reviews list

struct ReviewsList: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var filtered: [Review] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.reviews }
        return model.reviews.filter { $0.noteTitle.localizedCaseInsensitiveContains(q) || $0.body.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let drafts = filtered.filter { !$0.isSent }
        let sent = filtered.filter(\.isSent).sorted { ($0.finishedOn ?? "") > ($1.finishedOn ?? "") }
        let attention = sent.filter { model.reviewStates[$0.id] == .missing || model.reviewStates[$0.id] == .conflict }
        if model.reviews.isEmpty {
            ContentUnavailableView {
                Label("No Reviews Yet", systemImage: "star.bubble")
            } description: {
                Text("Open a movie and click Write Review, or open a show and review a season. Already review in Obsidian? Import those notes.")
            } actions: {
                Button("Import from Obsidian...") { model.showingImport = true }
            }
        } else {
            List {
                Section {
                    HStack {
                        Text(syncLabel).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Sync from Obsidian") { Task { await model.syncReviews(force: true) } }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                if !attention.isEmpty {
                    Section("Needs Attention") {
                        ForEach(attention) { r in row(r) }
                    }
                }
                if !drafts.isEmpty {
                    Section("Drafts") {
                        ForEach(drafts) { r in row(r) }
                    }
                }
                if !sent.isEmpty {
                    Section("Sent to Obsidian (\(sent.count))") {
                        ForEach(sent) { r in row(r) }
                    }
                }
            }
            .searchable(text: $query, placement: .toolbar, prompt: "Search reviews")
        }
    }

    private var syncLabel: String {
        guard let last = model.lastReviewSync else { return "Not synced with Obsidian yet" }
        return "Synced with Obsidian \(last.formatted(date: .omitted, time: .shortened))"
    }

    private func row(_ r: Review) -> some View {
        Button {
            model.editingReview = r
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.noteTitle).font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        StarsLabel(rating: r.rating)
                        Text(DateText.pretty(r.finishedOn)).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                Spacer()
                switch model.reviewStates[r.id] {
                case .missing:
                    Text("Note missing").font(.caption.bold()).foregroundStyle(.red)
                case .conflict:
                    Text("Changed in both").font(.caption.bold()).foregroundStyle(.orange)
                default:
                    EmptyView()
                }
                Image(systemName: r.mediaType == .movie ? "film" : "tv").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}
