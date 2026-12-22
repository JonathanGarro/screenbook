import SwiftUI
import WatchlistCore

/// titles mentioned in a review, offered as chips: click to link the first mention, x to leave it
struct TitleLinkBar: View {
    @Binding var text: String
    let targets: [TitleTarget]
    let excluding: [String]

    @State private var found: [TitleLinks.Suggestion] = []
    @State private var dismissed: Set<TitleTarget> = []

    private struct Key: Equatable { let text: String; let targets: Int; let excluding: [String] }

    var body: some View {
        let shown = found.filter { !dismissed.contains($0.target) }
        // the container always exists, so the search runs before there is anything to show
        VStack(spacing: 0) {
            if !shown.isEmpty {
                HStack(spacing: 6) {
                    Text("Link to").font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(shown, id: \.target) { chip($0) } }
                    }
                }
            }
        }
        // shortly after typing stops, off the main thread
        .task(id: Key(text: text, targets: targets.count, excluding: excluding)) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let (current, all, own) = (text, targets, excluding)
            let result = await Task.detached(priority: .userInitiated) {
                TitleLinks.find(in: current, targets: all, excluding: own)
            }.value
            if !Task.isCancelled { found = result }
        }
    }

    private func chip(_ s: TitleLinks.Suggestion) -> some View {
        HStack(spacing: 5) {
            Button { link(s) } label: {
                HStack(spacing: 4) {
                    Text(s.text)
                    if s.text != s.target.name { Text("→ \(s.target.name)").foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Link \(s.text)")
            .help("Link to \(s.target.link)")
            Button { dismissed.insert(s.target) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Don't link \(s.text)")
            .help("Don't link")
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
    }

    private func link(_ s: TitleLinks.Suggestion) {
        guard let updated = TitleLinks.apply(s, to: text) else { return }
        text = updated
        found.removeAll { $0 == s }
    }
}
