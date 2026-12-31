import SwiftUI

/// Sheet: create a training plan — from scratch (days + picked exercises)
/// or from a saved workout (its exercises/sets become day targets).
/// The plan is sent only on explicit save; while the sheet is open
/// everything stays a local draft.
struct PlanEditorView: View {
    let onCreated: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .scratch
    @State private var name = ""
    @State private var goal = ""
    @State private var days: [PlanDraftDay] = [PlanDraftDay()]
    @State private var workouts: [WorkoutSummary] = []
    @State private var selectedWorkout: WorkoutSummary?
    @State private var workoutsError: String?
    @State private var pickingExercise = false
    @State private var pickingDayId: String?
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDiscard = false
    /// Stable id for a retried create (the API dedupes by id).
    @State private var createId = newId()

    private enum Mode: String, CaseIterable, Identifiable {
        case scratch, fromWorkout
        var id: String { rawValue }
    }

    init(onCreated: @escaping () -> Void = {}) {
        self.onCreated = onCreated
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("common.name", text: $name)
                        .maxLength($name, 120)
                    TextField("Plan goal", text: $goal, axis: .vertical)
                        .keyboardDone()
                        .lineLimit(1...3)
                        .maxLength($goal, 500)
                }

                Section {
                    Picker("Source", selection: $mode) {
                        Text("From scratch").tag(Mode.scratch)
                        Text("From a workout").tag(Mode.fromWorkout)
                    }
                    .pickerStyle(.segmented)
                }

                switch mode {
                case .scratch:
                    scratchSections
                case .fromWorkout:
                    workoutSection
                }
            }
            .navigationTitle("New plan")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                }
            }
            .bottomSaveBar(
                title: "Save",
                message: saveMessage ?? error,
                isEnabled: canSave && !saving,
                isSaving: saving
            ) { Task { await save() } }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
            .sheet(isPresented: $pickingExercise) {
                ExercisePickerView { exercise in
                    addExercise(exercise)
                }
            }
            .task { await loadWorkouts() }
        }
    }

    // MARK: From scratch

    private var scratchSections: some View {
        Group {
            ForEach($days) { $day in
                daySection($day)
            }
            Section {
                Button("Add day", systemImage: "plus.circle.fill") {
                    days.append(PlanDraftDay())
                }
                .disabled(days.count >= PlanLimits.days)
            }
        }
    }

    private func daySection(_ day: Binding<PlanDraftDay>) -> some View {
        let value = day.wrappedValue
        return Section {
            TextField("Day name", text: day.name)
                .maxLength(day.name, 120)
            ForEach(day.exercises) { exercise in
                let draft = exercise.wrappedValue
                let count = draft.targetSets
                HStack(spacing: 8) {
                    Text(verbatim: draft.exerciseName)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Stepper(value: exercise.targetSets, in: 1...100) {
                        Text("\(count) sets")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) {
                        removeExercise(dayId: value.id, exerciseId: draft.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    // Without a style of its own a tap anywhere on the row deletes.
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete")
                }
            }
            Button("Add exercise", systemImage: "plus.circle.fill") {
                pickingDayId = value.id
                pickingExercise = true
            }
            .disabled(value.exercises.count >= PlanLimits.exercisesPerDay)
            if days.count > 1 {
                Button("Delete day", role: .destructive) {
                    days.removeAll { $0.id == value.id }
                }
            }
        } header: {
            Text(verbatim: value.name.trimmingCharacters(in: .whitespaces).isEmpty
                ? String(localized: "Day")
                : value.name)
        }
    }

    private func addExercise(_ exercise: Exercise) {
        guard let pickingDayId,
              let index = days.firstIndex(where: { $0.id == pickingDayId }) else { return }
        days[index].exercises.append(
            PlanDraftExercise(exerciseId: exercise.id, exerciseName: exercise.name)
        )
    }

    private func removeExercise(dayId: String, exerciseId: String) {
        guard let index = days.firstIndex(where: { $0.id == dayId }) else { return }
        days[index].exercises.removeAll { $0.id == exerciseId }
    }

    // MARK: From a saved workout

    private var workoutSection: some View {
        Section {
            if let workoutsError, workouts.isEmpty {
                ErrorText(message: workoutsError)
            } else {
                Picker("Choose a saved workout", selection: $selectedWorkout) {
                    Text("None").tag(WorkoutSummary?.none)
                    ForEach(workouts) { workout in
                        Text(verbatim: workoutLabel(workout)).tag(Optional(workout))
                    }
                }
            }
        }
    }

    private func workoutLabel(_ workout: WorkoutSummary) -> String {
        let title = workout.title.isEmpty
            ? workout.exerciseNames.prefix(3).joined(separator: ", ")
            : workout.title
        return "\(DayString.short(workout.date)) · \(title)"
    }

    private func loadWorkouts() async {
        let person = appState.activePersonId
        if workouts.isEmpty, let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) {
            workouts = cached.filter { $0.exerciseCount > 0 }
        }
        do {
            let list = try await APIClient.shared.workouts(person: person)
            workouts = list.filter { $0.exerciseCount > 0 }
        } catch {
            guard !Task.isCancelled else { return }
            if workouts.isEmpty { workoutsError = error.localizedDescription }
        }
    }

    // MARK: Save

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && (mode == .scratch || selectedWorkout != nil)
    }

    private var saveMessage: String? {
        if trimmedName.isEmpty { return String(localized: "Enter a plan name.") }
        if mode == .fromWorkout, selectedWorkout == nil {
            return String(localized: "Choose a saved workout.")
        }
        return nil
    }

    private var isDirty: Bool {
        !name.isEmpty || !goal.isEmpty || selectedWorkout != nil
            || days.count > 1
            || days.contains { !$0.name.isEmpty || !$0.exercises.isEmpty }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            let input: TrainingPlanInput
            switch mode {
            case .scratch:
                input = TrainingPlanInput(
                    id: createId,
                    name: trimmedName,
                    goal: goal.trimmingCharacters(in: .whitespaces),
                    isActive: false,
                    days: days.map(dayInput)
                )
            case .fromWorkout:
                guard let selectedWorkout else { return }
                let workout = try await APIClient.shared.workout(
                    selectedWorkout.id, person: appState.activePersonId
                )
                // Combo movement names go into the plan notes.
                await library.loadIfNeeded()
                input = TrainingPlanInput(
                    id: createId,
                    name: trimmedName,
                    goal: goal.trimmingCharacters(in: .whitespaces),
                    isActive: false,
                    days: workout.asPlanDays(nameOf: { library.name($0) })
                )
            }
            _ = try await APIClient.shared.createPlan(input, person: appState.activePersonId)
            onCreated()
            dismiss()
        } catch let caught {
            // Keep the sheet (and the draft) open so the save can be retried.
            error = caught.localizedDescription
        }
    }

    private func dayInput(_ day: PlanDraftDay) -> PlanDayInput {
        let dayName = day.name.trimmingCharacters(in: .whitespaces)
        var input = PlanDayInput(
            id: day.id,
            name: dayName.isEmpty ? String(localized: "Day") : dayName
        )
        input.exercises = day.exercises.map { exercise in
            var exerciseInput = PlanExerciseInput(id: exercise.id, exerciseId: exercise.exerciseId)
            exerciseInput.targetSets = exercise.targetSets
            return exerciseInput
        }
        return input
    }
}

/// Local editor state for one plan day (ids are generated once, so a
/// retried save reuses the same day / exercise ids).
private struct PlanDraftDay: Identifiable {
    let id = newId()
    var name = ""
    var exercises: [PlanDraftExercise] = []
}

/// Local editor state for one plan exercise.
private struct PlanDraftExercise: Identifiable {
    let id = newId()
    var exerciseId: String
    var exerciseName: String
    var targetSets = 3
}
