import SwiftUI

/// Exercise library with full-text search, filters and custom exercises.
/// Pushed from the Workouts tab (no own NavigationStack).
struct ExercisesView: View {
    @Environment(ExerciseStore.self) private var store
    @State private var query = ""
    @State private var results: [Exercise]?
    @State private var searching = false
    @State private var modality: String?
    @State private var category: String?
    @State private var customOnly = false
    @State private var showArchived = false
    @State private var creating = false
    @State private var choosingDatasets = false

    var body: some View {
        screen
    }

    private var screen: some View {
            List {
                if let error = store.error, store.all.isEmpty {
                    Section {
                        ErrorText(message: error)
                        Button("Try again") { Task { await store.load() } }
                    }
                }
                Section {
                    ForEach(visible) { exercise in
                        NavigationLink {
                            ExerciseDetailView(exerciseId: exercise.id)
                        } label: {
                            ExerciseRow(exercise: exercise)
                        }
                    }
                } header: {
                    if !store.hiddenDatasets.isEmpty {
                        Button { choosingDatasets = true } label: {
                            Label("Some datasets are off. Change", systemImage: "square.stack.3d.up.slash")
                                .font(.footnote)
                                .textCase(nil)
                        }
                    }
                } footer: {
                    if !visible.isEmpty {
                        Text("Exercises: \(visible.count)")
                    }
                }
            }
            .overlay {
                if store.isLoading && store.all.isEmpty {
                    ProgressView()
                } else if store.loaded, visible.isEmpty, !searching {
                    if query.isEmpty {
                        ContentUnavailableView("No exercises", systemImage: "figure.strengthtraining.traditional",
                                               description: Text("Change the filters or add a custom exercise."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .searchable(text: $query, prompt: Text("Name, alias, muscle…"))
            .refreshable { await store.load() }
            .navigationTitle("Exercises")
            .appNavigationChrome()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filterMenu }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Exercise datasets", systemImage: store.hiddenDatasets.isEmpty ? "square.stack.3d.up" : "square.stack.3d.up.fill") {
                        choosingDatasets = true
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New exercise", systemImage: "plus") { creating = true }
                }
            }
            .sheet(isPresented: $creating) {
                ExerciseEditorView(exercise: nil)
            }
            .sheet(isPresented: $choosingDatasets) {
                ExerciseDatasetsView()
            }
            .task { await store.loadIfNeeded() }
            .task(id: query) { await search() }
    }

    private var filtersActive: Bool { modality != nil || category != nil || customOnly || showArchived }

    private var filterMenu: some View {
        Menu {
            Picker("Type", selection: $modality) {
                Text("All types").tag(String?.none)
                ForEach(Labels.modalities, id: \.self) { Text(Labels.modality($0)).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
            Picker("Category", selection: $category) {
                Text("All categories").tag(String?.none)
                ForEach(Labels.categories, id: \.self) { Text(Labels.category($0)).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
            Toggle("Custom only", isOn: $customOnly)
            Toggle("Show archived", isOn: $showArchived)
            if filtersActive {
                Button("Clear filters", systemImage: "xmark.circle", role: .destructive) {
                    modality = nil
                    category = nil
                    customOnly = false
                    showArchived = false
                }
            }
        } label: {
            Image(systemName: filtersActive
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(Text("Filters"))
    }

    private var visible: [Exercise] {
        let base = query.trimmingCharacters(in: .whitespaces).isEmpty ? store.all : (results ?? localMatches)
        return base.filter { e in
            store.isEnabled(e)
                && (showArchived || !e.archived)
                && (!customOnly || e.isCustom)
                && (modality == nil || e.modality == modality)
                && (category == nil || e.category == category)
        }
    }

    private var localMatches: [Exercise] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return store.all.filter { e in
            ([e.name] + e.aliases + e.muscles).contains {
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q)
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = nil; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            // Filters apply after the server's limit, so ask for more than is usually shown.
            let refs = try await APIClient.shared.searchExercises(q, limit: 500)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            results = refs.compactMap { store.byId[$0.id] }.filter { seen.insert($0.id).inserted }
        } catch {
            if !Task.isCancelled { results = nil }
        }
    }
}

/// Sheet: switch whole exercise datasets on or off (kept on the phone).
struct ExerciseDatasetsView: View {
    @Environment(ExerciseStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error = store.error {
                    Section { ErrorText(message: error) }
                }
                Section {
                    ForEach(store.datasets) { item in
                        Toggle(isOn: Binding(
                            get: { store.isEnabledDataset(item.dataset.key) },
                            set: { store.setDataset(item.dataset.key, enabled: $0) }
                        )) {
                            HStack(spacing: 12) {
                                Image(systemName: item.dataset.icon)
                                    .foregroundStyle(.tint)
                                    .frame(width: 32, height: 32)
                                    .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: item.dataset.title)
                                    if let detail = item.dataset.detail {
                                        Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text("Exercises: \(item.count)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!store.canToggleDataset(item.dataset.key))
                    }
                } footer: {
                    Text("Datasets you turn off disappear from the exercise list and the exercise picker. Your saved workouts stay the same. At least one dataset stays on.")
                }
                if !store.hiddenDatasets.isEmpty {
                    Section {
                        Button("Turn all on", systemImage: "checkmark.circle") {
                            for item in store.datasets { store.setDataset(item.dataset.key, enabled: true) }
                        }
                    }
                }
            }
            .overlay {
                if store.isLoading && store.all.isEmpty { ProgressView() }
            }
            .navigationTitle("Exercise datasets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("common.doneButton") { dismiss() } }
            }
            .task { await store.loadIfNeeded() }
        }
        .presentationDetents([.medium, .large])
    }
}
