import SwiftUI

/// Tab: logged workouts, newest first, grouped by month.
struct WorkoutsView: View {
    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(LiveStore.self) private var live
    @State private var state: LoadState<[WorkoutSummary]> = .idle
    @State private var creating = false
    @State private var pendingDelete: WorkoutSummary?
    @State private var actionError: String?
    @State private var deleted = 0
    @State private var healthWorkouts: [HealthWorkout] = []

    var body: some View {
        NavigationStack {
            LoadStateView(state: state, retry: load) { workouts in
                List {
                    Section {
                        NavigationLink {
                            PlansView()
                        } label: {
                            Label("Training plans", systemImage: "calendar.badge.clock")
                        }
                    }
                    if workouts.isEmpty && healthWorkouts.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label("No workouts", systemImage: "dumbbell")
                            } description: {
                                Text("Start a workout with the Start workout button on the Today card, or add it manually with +.")
                            }
                        }
                    }
                    ForEach(months(workouts)) { group in
                        Section(group.id) {
                            ForEach(group.items) { item in
                                switch item {
                                case .app(let workout):
                                    NavigationLink {
                                        WorkoutDetailView(workoutId: workout.id, onChange: load)
                                    } label: {
                                        WorkoutRow(workout: workout)
                                    }
                                    .swipeActions {
                                        Button("Delete", systemImage: "trash", role: .destructive) {
                                            pendingDelete = workout
                                        }
                                    }
                                case .health(let workout):
                                    NavigationLink {
                                        HealthWorkoutDetailView(workout: workout)
                                    } label: {
                                        HealthWorkoutRow(workout: workout)
                                    }
                                }
                            }
                        }
                    }
                }
                .screenRefresh(loadOnAppear: false, refresh: load, onOutboxFlushed: load, onHealthSync: loadHealth)
            }
            .navigationTitle("Workouts")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        ExercisesView()
                    } label: {
                        Label("Exercises", systemImage: "figure.strengthtraining.traditional")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New workout", systemImage: "plus") { creating = true }
                }
            }
            .sheet(isPresented: $creating) {
                WorkoutEditorView(workoutId: nil, draft: WorkoutDraft()) { _ in
                    Task { await load() }
                }
            }
            .alert(
                "Delete this workout?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete
            ) { workout in
                Button("Delete", role: .destructive) { Task { await delete(workout) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This can't be undone.")
            }
            .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .sensoryFeedback(.success, trigger: deleted)
            .onChange(of: live.savedCount) { Task { await load() } }
        }
        .appNavigationChrome()
        .keepsTabBarVisible("workouts")
        // Runs again each time the tab is shown: workouts also change on other tabs.
        .task { await load() }
    }

    /// A history line: a PreWorkout workout or one imported from Apple Health.
    private enum HistoryItem: Identifiable {
        case app(WorkoutSummary)
        case health(HealthWorkout)

        var id: String {
            switch self {
            case .app(let workout): return "app-" + workout.id
            case .health(let workout): return "health-" + workout.uuid
            }
        }

        var date: String {
            switch self {
            case .app(let workout): return String(workout.date.prefix(10))
            case .health(let workout): return workout.date
            }
        }

        /// Sorts workouts of the same day; Health ones by start time.
        var sortKey: String {
            switch self {
            case .app(let workout): return workout.date
            case .health(let workout): return workout.date + "T" + workout.start
            }
        }
    }

    private struct MonthGroup: Identifiable {
        /// Localized month label (also the section title)
        let id: String
        var items: [HistoryItem]
    }

    private func months(_ workouts: [WorkoutSummary]) -> [MonthGroup] {
        let all = workouts.map(HistoryItem.app) + healthWorkouts.map(HistoryItem.health)
        let sorted = all.sorted { ($0.date, $0.sortKey) > ($1.date, $1.sortKey) }
        var result: [MonthGroup] = []
        for item in sorted {
            let month = DayString.month(item.date)
            if result.last?.id == month {
                result[result.count - 1].items.append(item)
            } else {
                result.append(MonthGroup(id: month, items: [item]))
            }
        }
        return result
    }

    private func loadHealth() async {
        let person = appState.activePersonId
        guard HealthSync.syncPersonId() == person else {
            healthWorkouts = []
            return
        }
        if healthWorkouts.isEmpty, let cached: [HealthWorkout] = DiskCache.read("health-workouts", person: person) {
            healthWorkouts = cached
        }
        if let list = try? await APIClient.shared.healthWorkouts(person: person) {
            healthWorkouts = list
        }
    }

    private func load() async {
        let person = appState.activePersonId
        // Every change is written to the cache at once, also one made on another tab.
        if let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) {
            state = .loaded(cached)
        } else if state.value == nil {
            state = .loading
        }
        await loadHealth()
        do {
            let list = try await APIClient.shared.workouts(person: person)
            state = .loaded(list)
        } catch {
            guard !Task.isCancelled else { return }
            if state.value == nil {
                state = .failed(error.localizedDescription)
            } else {
                actionError = error.localizedDescription
            }
        }
    }

    private func delete(_ workout: WorkoutSummary) async {
        do {
            try await APIClient.shared.deleteWorkout(workout.id, person: appState.activePersonId)
            deleted += 1
            if case .loaded(let list) = state {
                state = .loaded(list.filter { $0.id != workout.id })
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

struct WorkoutRow: View {
    let workout: WorkoutSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(workout.title.isEmpty ? (workout.planDayName ?? String(localized: "Workout")) : workout.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(DayString.short(workout.date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !workout.exerciseNames.isEmpty {
                Text(workout.exerciseNames.joined(separator: ", "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 12) {
                if workout.exerciseCount > 0 {
                    Label("\(workout.exerciseCount) exercises", systemImage: "figure.strengthtraining.traditional")
                }
                if workout.setCount > 0 {
                    Label("\(workout.setCount) sets", systemImage: "number")
                }
                if let minutes = workout.durationMin {
                    Label("\(minutes) min", systemImage: "clock")
                }
                if let rpe = workout.rpe {
                    Text(verbatim: "RPE \(rpe.short())")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
    }
}
