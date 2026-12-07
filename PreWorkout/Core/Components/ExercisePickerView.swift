import SwiftUI
import UIKit

/// Sheet: pick one exercise from the library (server full-text search).
/// Pass `placement` to push the next step on the same sheet (do not dismiss
/// and present another sheet: that crashes on iOS 26/27 when the search
/// keyboard is up).
struct ExercisePickerView<Placement: View>: View {
    let onPick: (Exercise) -> Void
    let placement: ((Exercise) -> Placement)?
    /// Live workout: exercises the user hid do not show up (also not in search).
    let excludeHidden: Bool

    @Environment(ExerciseStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dismissSearch) private var dismissSearch
    @State private var query = ""
    @State private var results: [Exercise]?
    @State private var searching = false
    @State private var placing: Exercise?
    @State private var reportedEmptyQuery: String?

    init(excludeHidden: Bool = false, onPick: @escaping (Exercise) -> Void) where Placement == EmptyView {
        self.onPick = onPick
        self.placement = nil
        self.excludeHidden = excludeHidden
    }

    init(
        excludeHidden: Bool = false,
        onPick: @escaping (Exercise) -> Void = { _ in },
        @ViewBuilder placement: @escaping (Exercise) -> Placement
    ) {
        self.onPick = onPick
        self.placement = placement
        self.excludeHidden = excludeHidden
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = store.error, store.all.isEmpty {
                    ErrorText(message: error)
                }
                ForEach(visible) { exercise in
                    Button {
                        pick(exercise)
                    } label: {
                        ExerciseRow(exercise: exercise)
                    }
                    .tint(.primary)
                }
            }
            .listStyle(.plain)
            .overlay {
                if store.isLoading && store.all.isEmpty {
                    ProgressView()
                } else if !query.isEmpty, !searching, visible.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .modifier(PickerSearch(text: $query, enabled: placing == nil))
            .navigationTitle("Choose exercise")
            .navigationBarTitleDisplayMode(.inline)
            .appNavigationChrome()
            .navigationDestination(item: $placing) { exercise in
                if let placement {
                    placement(exercise)
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationBarBackButtonHidden(true)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await store.loadIfNeeded() }
            .task(id: query) { await search() }
        }
    }

    /// Unique by id: a search hit can appear twice (name + alias) and ForEach
    /// would otherwise get duplicate identities.
    private var visible: [Exercise] {
        let list: [Exercise]
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            list = store.enabled.filter { !$0.archived }
        } else {
            list = (results ?? localMatches).filter(store.isEnabled)
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted && !(excludeHidden && store.isHidden($0.id)) }
    }

    private var localMatches: [Exercise] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return store.all.filter { exercise in
            ([exercise.name] + exercise.aliases).contains {
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q)
            }
        }
    }

    private func pick(_ exercise: Exercise) {
        if placement != nil {
            // Stay on this sheet and push placement. Dismissing the search
            // sheet to present another one aborts in UIKeyboardLayoutGuide
            // on iOS 26/27 (TestFlight builds 29 and 31).
            dismissSearch()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            placing = exercise
            return
        }
        onPick(exercise)
        dismiss()
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            results = nil
            reportedEmptyQuery = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let refs = try await APIClient.shared.searchExercises(q)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            results = refs.compactMap { store.byId[$0.id] }.filter { seen.insert($0.id).inserted }
            reportEmptySearchIfNeeded(query: q)
        } catch {
            // Offline / failed search: fall back to local matching.
            if !Task.isCancelled {
                results = nil
                reportEmptySearchIfNeeded(query: q)
            }
        }
    }

    /// Fires once per settled zero-result query. `query` is the normalized
    /// search text (not personal data) so missing exercises can be found.
    private func reportEmptySearchIfNeeded(query: String) {
        let normalized = Analytics.normalizedSearchQuery(query)
        guard visible.isEmpty, reportedEmptyQuery != normalized else { return }
        reportedEmptyQuery = normalized
        Analytics.send("ExerciseSearch.noResults", [
            "query": normalized,
            "queryLength": Analytics.queryLengthBucket(query.count),
        ])
    }
}

/// Library row: name, category · difficulty, custom / archived tags.
struct ExerciseRow: View {
    let exercise: Exercise
    @Environment(ExerciseStore.self) private var store

    var body: some View {
        let hidden = store.isHidden(exercise.id)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(exercise.name)
                    .foregroundStyle(exercise.archived || hidden ? .secondary : .primary)
                if exercise.isCustom { Tag("Custom") }
                if exercise.archived { Tag("exercise.archivedTag", color: .secondary) }
                if hidden {
                    Label("Hidden", systemImage: "eye.slash")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 4) {
                Text(Labels.category(exercise.category))
                if let difficulty = exercise.difficulty {
                    Text(verbatim: "·")
                    Text(Labels.difficulty(difficulty))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// Keep the always-visible search drawer off the placement destination
/// so its hairline does not overlap that screen during the push.
private struct PickerSearch: ViewModifier {
    @Binding var text: String
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(
                text: $text,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search exercises")
            )
        } else {
            content
        }
    }
}
