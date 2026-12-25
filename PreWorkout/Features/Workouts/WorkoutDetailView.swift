import SwiftUI

struct WorkoutDetailView: View {
    let workoutId: String
    /// Called after an edit or delete so the list can refresh.
    var onChange: () async -> Void = {}

    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState<Workout> = .idle
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var actionError: String?

    var body: some View {
        LoadStateView(state: state, retry: load) { workout in
            let supersets = SupersetLabels.labels(for: workout.exercises)
            List {
                Section {
                    LabeledContent("Date", value: DayString.label(workout.date))
                    if let category = appState.category(workout.categoryId) {
                        LabeledContent("Category", value: category.displayName)
                    }
                    if let minutes = workout.durationMin {
                        LabeledContent("common.time", value: "\(minutes) min")
                    }
                    if let rpe = workout.rpe {
                        LabeledContent("Session RPE", value: rpe.short())
                    }
                }

                ForEach(workout.exercises) { exercise in
                    Section {
                        if exercise.isSession {
                            Text(SessionFormat.summary(exercise))
                        } else {
                        ForEach(Array(exercise.sets.enumerated()), id: \.offset) { index, set in
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: "\(index + 1).")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(SetFormat.summary(set, addedWeight: isAddedWeight(exercise)))
                                    if !set.notes.isEmpty {
                                        Text(set.notes).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if set.isWarmup { Tag("Warm-up", color: .orange) }
                            }
                        }
                        }
                        if !exercise.isSession, !exercise.notes.isEmpty {
                            Text(exercise.notes).font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            groupingTags(exercise, superset: exercise.groupId.flatMap { supersets[$0] })
                            NavigationLink {
                                ExerciseDetailView(exerciseId: exercise.exerciseId)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(comboTitle(exercise))
                                    if let variant = exercise.variant, !variant.isEmpty {
                                        Text(verbatim: "· \(variant)")
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .textCase(nil)
                    }
                }

                if !workout.notes.isEmpty {
                    Section("Notes") { Text(workout.notes) }
                }
            }
            .refreshable { await load() }
            .navigationTitle(workout.title.isEmpty ? String(localized: "Workout") : workout.title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(Text("More"))
                }
            }
            .sheet(isPresented: $editing) {
                WorkoutEditorView(workoutId: workout.id, draft: WorkoutDraft(workout)) { saved in
                    state = .loaded(saved)
                    Task { await onChange() }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete this workout?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
        .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task {
            await exercises.loadIfNeeded()
            await appState.loadCategoriesIfNeeded()
            if state.isIdle { await load() }
        }
    }

    private func load() async {
        let person = appState.activePersonId
        if state.value == nil, let cached: Workout = DiskCache.read("workout-\(workoutId)", person: person) {
            state = .loaded(cached)
        } else if state.value == nil {
            state = .loading
        }
        do {
            state = .loaded(try await APIClient.shared.workout(workoutId, person: person))
        } catch {
            guard !Task.isCancelled else { return }
            if state.value == nil { state = .failed(error.localizedDescription) } else { actionError = error.localizedDescription }
        }
    }

    private func delete() async {
        do {
            try await APIClient.shared.deleteWorkout(workoutId, person: appState.activePersonId)
            await onChange()
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Weight on a body-weight exercise is extra load; unknown exercises get no sign.
    private func isAddedWeight(_ exercise: WorkoutExercise) -> Bool {
        guard let known = exercises.byId[exercise.exerciseId] else { return false }
        return known.measurement != "reps_weight"
    }

    @ViewBuilder
    private func groupingTags(_ exercise: WorkoutExercise, superset: String?) -> some View {
        if superset != nil || exercise.sequence.count > 1 {
            HStack(spacing: 6) {
                if let superset { Tag("Superset \(superset)", color: .purple) }
                if exercise.sequence.count > 1 { Tag("Combo") }
            }
        }
    }

    private func comboTitle(_ exercise: WorkoutExercise) -> String {
        let ids = exercise.sequence.count > 1 ? exercise.sequence : [exercise.exerciseId]
        return ids.map { exercises.name($0) }.joined(separator: " → ")
    }
}
