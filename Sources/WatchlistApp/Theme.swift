import SwiftUI

// look and feel: the purple from the website, close to obsidian's

enum Theme {
    static let accent = Color(light: 0x4b44c8, dark: 0x8a84ff)
    static let accentSoft = Color(light: 0x4b44c8, dark: 0x8a84ff).opacity(0.16)
    static let sidebarSelection = Color.primary.opacity(0.08)
    /// the raised sidebar panel, a step lighter than the window around it
    static let panel = Color(light: 0xffffff, dark: 0x3a3d42)
    static let panelEdge = Color(light: 0x000000, dark: 0xffffff).opacity(0.10)
}

private struct RowSelectedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// true inside a list row that is drawn selected, so text can switch to white on the purple box
    var rowSelected: Bool {
        get { self[RowSelectedKey.self] }
        set { self[RowSelectedKey.self] = newValue }
    }
}

extension View {
    /// a row in a RowStack that selects on click and shows the purple rounded box when selected
    func selectableRow(_ id: String, selection: Binding<String?>) -> some View {
        let on = selection.wrappedValue == id
        return self
            .environment(\.rowSelected, on)
            .foregroundStyle(on ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Theme.accent : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { selection.wrappedValue = id }
    }
}

/// a count badge for a poster's corner: white on solid purple, flipped to purple on white when its row is
/// selected so it still stands out on the purple box. the ring in the panel color separates it from the art.
struct CountBadge: View {
    @Environment(\.rowSelected) private var selected
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(selected ? Theme.accent : Color.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(Capsule().fill(selected ? Color.white : Theme.accent))
            .overlay(Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
    }
}

// tab strip

/// one tab in a TabStrip: its label, an optional count shown as a pill after it, and a tooltip
struct TabItem<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var count: Int?
    var help: String?
    var id: Value { value }
}

/// full-width tabs in a grey track, the selected one filled purple. what's new, to watch and library share it.
/// each tab keeps at least 12 points either side of its label. when the labels with their count pills do not
/// fit at that padding, the padding tightens to 7 to keep the pills, and only below that are the pills left out.
struct TabStrip<Value: Hashable>: View {
    @Binding var selection: Value
    let items: [TabItem<Value>]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip(compact: false, padding: 12)
            strip(compact: false, padding: 7)
            strip(compact: true, padding: 12)
        }
    }

    private func strip(compact: Bool, padding: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                tab(item, compact: compact, padding: padding)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
    }

    private func tab(_ item: TabItem<Value>, compact: Bool, padding: CGFloat) -> some View {
        let on = selection == item.value
        let fill: Color = on ? Theme.accent : Color.clear
        let count: Int? = compact ? nil : item.count
        return Button {
            selection = item.value
        } label: {
            HStack(spacing: 5) {
                Text(item.label)
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                if let count {
                    TabCountPill(count: count, selected: on)
                }
            }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, padding)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 6).fill(fill))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.help ?? "")
    }
}

/// the count inside a tab: a small grey pill, or a translucent white one on the selected purple tab
private struct TabCountPill: View {
    let count: Int
    let selected: Bool

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .frame(minWidth: 16)
            .background(Capsule().fill(selected ? Color.white.opacity(0.25) : Color.primary.opacity(0.12)))
    }
}

// row stack

/// a scrolling column of selectable rows that lines up with the tab strip above it: 10 points from each edge
/// of the column, the same as the strip. used instead of a list, whose own margins push rows further in.
/// given ids, up and down arrows move the selection and scroll to keep it in view.
struct RowStack<Content: View>: View {
    var ids: [String]?
    @Binding var selection: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { content }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
            .focusable(ids != nil)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, proxy) }
            .onKeyPress(.upArrow) { move(-1, proxy) }
        }
    }

    private func move(_ step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let ids, !ids.isEmpty else { return .ignored }
        let i = selection.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : ids.count)
        let id = ids[min(ids.count - 1, max(0, i + step))]
        selection = id
        proxy.scrollTo(id)
        return .handled
    }
}

// search field

/// a search box the same height and shape as a TabStrip: the tabs' 5 point padding plus the track's 2
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
        // a purple edge while typing, in place of the system focus ring
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent.opacity(focused ? 0.6 : 0), lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

// squircle button

/// a small icon button in a rounded square, the grey of the tab track, for actions on one title
struct SquircleButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.14 : 0.07)))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
