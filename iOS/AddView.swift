import SwiftUI
import WatchlistCore

// search tmdb and add

struct AddView: View {
    @Environment(PhoneModel.self) private var model
    @State private var text = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        List {
            if !model.hasKey {
                Text("Add your TMDB key in Settings, on the What's New tab, to search.").foregroundStyle(.secondary)
            } else if results.isEmpty && !text.isEmpty && !searching {
                Text("No results.").foregroundStyle(.secondary)
            }
            ForEach(results, id: \.id) { r in
                NavigationLink(value: r) {
                    HStack(spacing: 12) {
                        Poster(url: r.posterURL, width: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.displayTitle).font(.body.weight(.medium)).lineLimit(2)
                            Text([r.kind == .tv ? "TV" : "Movie", r.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        AddResultButton(result: r)
                    }
                }
            }
        }
        .navigationDestination(for: SearchResult.self) { r in SearchResultScreen(result: r) }
        .navigationTitle("Add")
        .searchable(text: $text, prompt: "Movies and TV shows")
        .searchFocused($searchFocused)
        // the search tab opens ready to type, keyboard up
        .onAppear { searchFocused = true }
        .task(id: text) {
            // a short pause so typing does not send a request per letter
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searching = true
            let found = await model.search(text)
            guard !Task.isCancelled else { return }
            results = found
            searching = false
        }
    }
}

// settings

struct SettingsView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(model.hasKey ? "Saved" : "API key or read access token", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save Key") {
                        let k = key
                        key = ""
                        Task { await model.saveKey(k) }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("TMDB")
                } footer: {
                    Text("Comes from your Mac through iCloud, end-to-end encrypted. To use a different key, paste it here and it syncs to your other devices.")
                }
                Section {
                    LabeledContent("Status", value: syncSummary)
                    Button("Sync Now") { Task { await model.cloud?.syncNow() } }
                } header: {
                    Text("iCloud Sync")
                } footer: {
                    Text("Your watchlist and watched episodes sync with Screenbook on your Mac. Reviews stay on the Mac.")
                }
                Section {
                    LabeledContent("Titles", value: "\(model.titles.count)")
                    if let last = model.lastChecked {
                        LabeledContent("Checked TMDB", value: last.formatted(.relative(presentation: .named)))
                    }
                    Button(model.checking ? "Checking..." : "Check TMDB Now") { Task { await model.check() } }
                        .disabled(model.checking || !model.hasKey)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var syncSummary: String {
        let st = model.syncStatus
        if let problem = st.problem { return problem }
        if st.pending > 0 { return "Sending \(st.pending)" }
        guard let last = st.lastSynced else { return "Waiting for iCloud" }
        return "Synced " + last.formatted(.relative(presentation: .named))
    }
}
