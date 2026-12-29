import SwiftUI
import WatchlistCore

// writing a review. it goes to the mac through icloud, and the mac writes the note in obsidian.

/// opens the review of a movie or season from its page, and says what became of it
struct ReviewRow: View {
    @Environment(PhoneModel.self) private var model
    let title: Title
    let season: Int
    @State private var editing: PhoneReview?

    var body: some View {
        let saved = model.savedReview(title, season: season)
        Button {
            editing = model.review(for: title, season: season)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.and.pencil").foregroundStyle(Theme.accent).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label(saved)).foregroundStyle(Theme.accent)
                    if let saved {
                        Text([ObsidianNote.stars(saved.rating), saved.state.label].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(saved.state == .exists || saved.state == .failed ? Color.orange : .secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sheet(item: $editing) { ReviewSheet(review: $0, original: saved) }
        .onAppear {
            // debug launch argument for screenshots, with -openTitle: -openReview YES
            if UserDefaults.standard.bool(forKey: "openReview") { editing = model.review(for: title, season: season) }
        }
    }

    private func label(_ saved: PhoneReview?) -> String {
        let verb = saved == nil ? "Write" : "Edit"
        return season > 0 ? "\(verb) Season \(season) Review" : "\(verb) Review"
    }
}

extension PhoneReview.State {
    var label: String {
        switch self {
        case .draft: return "Draft, not sent"
        case .waiting: return "Waiting for your Mac"
        case .sent: return "In Obsidian"
        case .exists: return "Needs your answer"
        case .failed: return "Not in Obsidian yet"
        }
    }
}

struct ReviewSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var review: PhoneReview
    /// the text when the sheet opened, to tell whether anything changed
    private let opened: PhoneReview
    /// what was saved when the sheet opened; nil for a new review
    @State private var original: PhoneReview?
    @State private var autosaved = false
    @State private var confirmCancel = false
    @State private var confirmDelete = false
    @State private var confirmReplace = false

    init(review: PhoneReview, original: PhoneReview?) {
        _review = State(initialValue: review)
        _original = State(initialValue: original)
        opened = review
    }

    private var changed: Bool { !review.sameText(as: opened) }
    private var isEmpty: Bool {
        review.rating == nil && review.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// an unsent draft can go as it is; one already sent only after an edit
    private var canSend: Bool { !isEmpty && (changed || opened.state == .draft) }

    var body: some View {
        NavigationStack {
            Form {
                if original != nil, !changed { status }
                Section {
                    LabeledContent("Rating") { PhoneStarPicker(rating: $review.rating) }
                    DatePicker("Finished on", selection: finished, displayedComponents: .date)
                    Toggle("Rewatch", isOn: $review.rewatch).tint(Theme.accent)
                }
                Section {
                    TextField("What did you think?", text: $review.body, axis: .vertical)
                        .lineLimit(8...)
                } header: {
                    Text("Review")
                } footer: {
                    Text("Your Mac adds this to Obsidian as \(review.noteTitle) the next time Screenbook is running there.")
                }
                // a review in obsidian is removed on the mac, which would send it here again otherwise
                if let original, original.state != .sent {
                    Section {
                        Button(original.state == .draft ? "Delete Draft" : "Discard This Version", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(review.mediaType == .movie ? "Movie Review" : "Season \(review.season) Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(changed ? "Cancel" : "Close") {
                        if changed { confirmCancel = true } else { discard() }
                    }
                    .confirmationDialog("Keep what you wrote?", isPresented: $confirmCancel, titleVisibility: .visible) {
                        Button("Save Draft") {
                            model.saveDraft(review)
                            dismiss()
                        }
                        Button("Discard Changes", role: .destructive) { discard() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { send(replace: false) }.disabled(!canSend)
                }
            }
            .confirmationDialog("Replace the review on your Mac?", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace", role: .destructive) { send(replace: true) }
            } message: {
                Text("Its rating, date and text are replaced with what you wrote here.")
            }
            .confirmationDialog("Discard what you wrote?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Discard", role: .destructive) {
                    model.deleteReview(review)
                    dismiss()
                }
            } message: {
                Text(original?.version.isEmpty == true ? "The draft will be lost."
                     : "If you have a review of this in Obsidian, it stays and shows here again after your Mac syncs.")
            }
        }
        .interactiveDismissDisabled(changed)
        // ios may quit the app in the background, so unsent text is kept as a draft
        .onChange(of: phase) { _, now in
            if now == .background, changed {
                model.saveDraft(review)
                autosaved = true
            }
        }
    }

    @ViewBuilder private var status: some View {
        // the live state, since the mac may answer while this is open
        let live = model.reviews[review.id] ?? opened
        Section {
            switch live.state {
            case .draft:
                Label("Draft, not sent", systemImage: "pencil.circle").foregroundStyle(.secondary)
            case .waiting:
                Label("Waiting for your Mac", systemImage: "clock").foregroundStyle(.secondary)
            case .sent:
                Label("In Obsidian", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Label("Your Mac could not save this yet. It will keep trying.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if let m = live.message { Text(m).font(.subheadline).foregroundStyle(.secondary) }
            case .exists:
                Label("You already have a review of this", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if let m = live.message { Text(m).font(.subheadline).foregroundStyle(.secondary) }
                Button("Replace It with This One") { confirmReplace = true }
            }
        }
    }

    private var finished: Binding<Date> {
        Binding(get: { Dates.date(review.finishedOn) ?? Date() }, set: { review.finishedOn = DateText.day($0) })
    }

    /// closes without keeping edits, undoing a draft saved while in the background
    private func discard() {
        if autosaved { model.restoreReview(review, to: original) }
        dismiss()
    }

    private func send(replace: Bool) {
        model.sendReview(review, replace: replace)
        dismiss()
    }
}

/// five stars with half-star precision: tap or drag, the left half of a star gives a half star
struct PhoneStarPicker: View {
    @Binding var rating: Double?
    private let size: CGFloat = 26
    private let spacing: CGFloat = 6

    var body: some View {
        HStack(spacing: 10) {
            if rating != nil {
                Button("Clear", systemImage: "xmark.circle.fill") { rating = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: spacing) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: symbol(i))
                        .font(.system(size: size - 4))
                        .frame(width: size, height: size)
                        .foregroundStyle(.yellow)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { rating = value(at: $0.location.x) })
            .accessibilityElement()
            .accessibilityLabel("Rating")
            .accessibilityValue(rating.map { "\(ObsidianNote.number($0)) stars" } ?? "Not rated")
            .accessibilityAdjustableAction { direction in
                let next = (rating ?? 0) + (direction == .increment ? 0.5 : -0.5)
                rating = next <= 0 ? nil : min(5, next)
            }
        }
    }

    private func value(at x: CGFloat) -> Double {
        let unit = size + spacing
        let i = max(0, min(4, Int(floor(x / unit))))
        return Double(i) + (x - CGFloat(i) * unit < size / 2 ? 0.5 : 1)
    }

    private func symbol(_ i: Int) -> String {
        let r = rating ?? 0
        return r >= Double(i) ? "star.fill" : (r >= Double(i) - 0.5 ? "star.leadinghalf.filled" : "star")
    }
}
