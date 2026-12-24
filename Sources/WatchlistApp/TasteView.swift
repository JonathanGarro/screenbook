import SwiftUI
import WatchlistCore

// insights, genres and themes: each one's average rating against your overall average

enum InsightMode: String, CaseIterable, Identifiable {
    case taste = "Genres and Themes"
    case scores = "Vs. Everyone Else"
    var id: String { rawValue }
}

struct InsightModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("View", selection: $model.insightMode) {
            ForEach(InsightMode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

struct TasteContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let taste = model.taste.only(model.tasteType)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("My Ratings by Genre and Theme").font(.title2.bold())
                Spacer()
                Picker("Type", selection: $model.tasteType) {
                    Text("All").tag(MediaType?.none)
                    Text("Movies").tag(MediaType?.some(.movie))
                    Text("TV").tag(MediaType?.some(.tv))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                Button {
                    Task { await model.loadTaste() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload from your notes")
            }

            if !model.tasteLoaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 300)
            } else if taste.tagged(.theme) + taste.tagged(.genre) == 0 {
                ContentUnavailableView("No Genres or Themes Yet", systemImage: "tag",
                                       description: Text("Add genres and themes in the review editor to see which ones you rate highest. They need a show index folder, in Settings under Obsidian Reviews."))
                    .frame(minHeight: 300)
            } else {
                Text(String(format: "Your average is %.2f stars across %d titles. Bars show how far above or below it you rate each one. Click one to list its titles.",
                            taste.average, taste.titles.count))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let span = Self.span(taste)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { panels(taste, span) }
                    VStack(spacing: 16) { panels(taste, span) }
                }
                Text("The order allows for how many titles each one has, so a high average from a few titles can sit below a slightly lower one from many. Those with fewer than \(Taste.minimumTitles) titles are not ranked. A show counts once, at the average of its seasons.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private func panels(_ taste: Taste, _ span: Double) -> some View {
        TastePanel(kind: .theme, taste: taste, span: span)
        TastePanel(kind: .genre, taste: taste, span: span)
    }

    /// the largest gap from your average, so both panels share one scale
    private static func span(_ taste: Taste) -> Double {
        let gaps = TagKind.allCases.flatMap { taste.scores($0) }.filter { !$0.tooFew }.map { abs($0.average - taste.average) }
        return max(gaps.max() ?? 0, 0.5)
    }
}

struct TastePanel: View {
    @Environment(AppModel.self) private var model
    let kind: TagKind
    let taste: Taste
    let span: Double

    var body: some View {
        let all = taste.scores(kind)
        let ranked = all.filter { !$0.tooFew }
        let few = all.filter(\.tooFew)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.plural).font(.headline)
                Text("\(taste.tagged(kind)) of \(taste.titles.count) titles have one").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Average, titles").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            ForEach(ranked) { s in
                TasteRow(score: s, overall: taste.average, span: span, selected: model.tasteTag == s.id) { model.tasteTag = s.id }
            }
            if ranked.isEmpty {
                Text("None has \(Taste.minimumTitles) rated titles yet.").foregroundStyle(.secondary).padding(6)
            }
            if !few.isEmpty {
                Text("Too few to rank: " + few.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.top, 8)
            }
        }
        .padding(12)
        .frame(minWidth: 400, maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(VizPalette.surface))
    }
}

/// one genre or theme: a bar from your average, right and blue when you rate it higher, left and orange when lower
struct TasteRow: View {
    let score: TagScore
    let overall: Double
    let span: Double
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let gap = score.average - overall
        Button(action: action) {
            HStack(spacing: 10) {
                Text(score.name).lineLimit(1).frame(width: 150, alignment: .leading)
                GeometryReader { geo in
                    let half = geo.size.width / 2
                    let width = max(2, half * min(1, abs(gap) / span))
                    ZStack(alignment: .leading) {
                        UnevenRoundedRectangle(topLeadingRadius: gap < 0 ? 4 : 0, bottomLeadingRadius: gap < 0 ? 4 : 0,
                                               bottomTrailingRadius: gap < 0 ? 0 : 4, topTrailingRadius: gap < 0 ? 0 : 4)
                            .fill(gap < 0 ? VizPalette.slots[1] : VizPalette.slots[0])
                            .frame(width: width, height: 12)
                            .offset(x: gap < 0 ? half - width : half)
                        Rectangle().fill(VizPalette.other).frame(width: 1, height: geo.size.height).offset(x: half)
                    }
                    .frame(height: geo.size.height)
                }
                Text(String(format: "%.2f", score.average)).monospacedDigit().frame(width: 36, alignment: .trailing)
                Text("\(score.count)").monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
            }
            .font(.callout)
            .frame(height: 24)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(format: "%.2f stars %@ your average", abs(gap), gap < 0 ? "below" : "above"))
        .accessibilityLabel(String(format: "%@, average %.2f stars, %d titles, %.2f %@ your average",
                                   score.name, score.average, score.count, abs(gap), gap < 0 ? "below" : "above"))
    }
}

/// middle column: the titles behind the chosen genre or theme
struct TasteTitles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let taste = model.taste.only(model.tasteType)
        let scores = TagKind.allCases.flatMap { taste.scores($0) }
        if let tag = scores.first(where: { $0.id == model.tasteTag }) {
            let rows = tag.kind == .genre ? taste.titles(genres: [tag.name]) : taste.titles(themes: [tag.name])
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tag.name).font(.headline)
                    Text(String(format: "%@, %d %@, average %.2f", tag.kind.label, tag.count, tag.count == 1 ? "title" : "titles", tag.average))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
                List(rows) { t in
                    Button { model.openReview(id: t.reviewID) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).lineLimit(1)
                                Text(t.mediaType == .movie ? "Movie" : t.reviewCount == 1 ? "TV, 1 season rated" : "TV, average of \(t.reviewCount) seasons")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(String(format: t.rating * 2 == (t.rating * 2).rounded() ? "%.1f" : "%.2f", t.rating))
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            ContentUnavailableView("Pick a Genre or Theme", systemImage: "tag", description: Text("Its titles are listed here, highest rated first."))
        }
    }
}
