import SwiftUI
import WatchlistCore

// genre and theme picker

/// chosen names as chips with a menu to add more, and suggestions below as dashed chips
struct TagField: View {
    let kind: String
    @Binding var names: [String]
    let known: [String]
    var suggested: [String] = []
    var choices: [TagSuggestions.Choice] = []
    /// why a new name can't be used, or nil when it can
    let problem: (String) async -> String?

    @State private var addingNew = false
    @State private var newName = ""
    @State private var newProblem: String?
    @State private var checking = false

    private var openSuggestions: [String] { suggested.filter { !names.containsTag($0) } }
    private var openChoices: [TagSuggestions.Choice] {
        choices.filter { c in !c.options.contains { names.containsTag($0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(names, id: \.self) { name in chip(name) }
                Menu("Add") {
                    ForEach(known.filter { !names.containsTag($0) }, id: \.self) { name in
                        Button(name) { add(name) }
                    }
                    Divider()
                    Button("New \(kind)...") {
                        newName = ""
                        newProblem = nil
                        addingNew = true
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Add \(kind.lowercased())")
                .popover(isPresented: $addingNew, arrowEdge: .bottom) { newForm }
            }
            if !openSuggestions.isEmpty {
                FlowLayout(spacing: 6) {
                    Text("Suggested").font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                    ForEach(openSuggestions, id: \.self) { name in suggestion(name) }
                }
            }
            ForEach(openChoices, id: \.self) { c in
                FlowLayout(spacing: 6) {
                    Text("TMDB says \(c.label). Which fits?").font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                    ForEach(c.options, id: \.self) { name in suggestion(name) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ name: String) -> some View {
        HStack(spacing: 4) {
            Text(name)
            Button { names.removeAll { $0 == name } } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
            .help("Remove \(name)")
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.accentSoft))
    }

    private func suggestion(_ name: String) -> some View {
        Button { add(name) } label: {
            Label(name, systemImage: "plus")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(name)")
    }

    private var newForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("New \(kind)", text: $newName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await addNew() } }
            Text(newProblem ?? "Its hub note is created when you send the review.")
                .font(.caption)
                .foregroundStyle(newProblem == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Add") { Task { await addNew() } }
                    .disabled(checking || newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private func add(_ name: String) {
        if !names.containsTag(name) { names.append(name) }
    }

    private func addNew() async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        // typing one that exists picks it
        if let match = (known + names).first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            add(match)
            addingNew = false
            return
        }
        checking = true
        defer { checking = false }
        newProblem = await problem(name)
        if newProblem == nil {
            add(name)
            addingNew = false
        }
    }
}

/// lays views out in rows, wrapping when a row is full
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, p) in zip(subviews, arrange(width: bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let s = view.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}
