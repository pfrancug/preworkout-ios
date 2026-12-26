import SwiftUI

/// Sheet: create or edit a workout (session fields, exercises, sets).
struct WorkoutEditorView: View {
    /// nil = new workout
    let workoutId: String?
    let onSaved: (Workout) -> Void

    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorkoutDraft
    @State private var pickingExercise = false
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDiscard = false
    @State private var saved = 0
    /// Stable id for a retried create (the API dedupes by id).
    @State private var createId = newId()
    /// Kept in state: the parent builds a new draft (new set ids) on every redraw.
    @State private var original: WorkoutDraft

    init(workoutId: String?, draft: WorkoutDraft, onSaved: @escaping (Workout) -> Void) {
        self.workoutId = workoutId
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
        _original = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            Form {
                sessionSection

                ForEach($draft.exercises) { $exercise in
                    exerciseSection($exercise)
                }

                Section {
                    Button("Add exercise", systemImage: "plus.circle.fill") { pickingExercise = true }
                        .disabled(draft.exercises.count >= WorkoutDraft.maxExercises)
                }

                Section("Notes") {
                    TextField("How did it go?", text: $draft.notes, axis: .vertical)
                        .keyboardDone()
                        .maxLength($draft.notes, 4000)
                        .lineLimit(3...10)
                }

                if let error {
                    Section { ErrorText(message: error) }
                }
            }
            .navigationTitle(workoutId == nil ? Text("New workout") : Text("Edit workout"))
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == original { dismiss() } else { confirmDiscard = true }
                    }
                }
            }
            .bottomSaveBar(
                title: "Save",
                message: draft.validationError,
                isEnabled: draft.validationError == nil,
                isSaving: saving
            ) { Task { await save() } }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .sheet(isPresented: $pickingExercise) {
                ExercisePickerView { exercise in
                    var set = WorkoutSet()
                    if exercise.measurement == "reps_weight" { set.weightKg = 0 }
                    draft.exercises.append(DraftExercise(exerciseId: exercise.id, sets: [set]))
                }
            }
            .interactiveDismissDisabled(draft != original || saving)
            .sensoryFeedback(.success, trigger: saved)
            .sensoryFeedback(.error, trigger: error) { _, new in new != nil }
            .task {
                await exercises.loadIfNeeded()
                await appState.loadCategoriesIfNeeded()
            }
        }
    }

    private var sessionSection: some View {
        Section {
            // An older future-dated workout still shows its own date, so it can be corrected.
            DatePicker("Date", selection: $draft.date, in: ...max(Date(), original.date), displayedComponents: .date)
            TextField("Title (optional)", text: $draft.title)
                .maxLength($draft.title, 120)
            Picker("Category", selection: $draft.categoryId) {
                Text("None").tag(String?.none)
                ForEach(appState.categories.filter { $0.archived != true || $0.id == draft.categoryId }) { category in
                    Text(verbatim: category.displayName).tag(Optional(category.id))
                }
            }
            IntField("Duration", value: $draft.durationMin, unit: "min", limit: Limits.sessionMinutes)
            DecimalField("Session RPE", value: $draft.rpe, limit: Limits.rpe)
        }
    }

    private func exerciseSection(_ exercise: Binding<DraftExercise>) -> some View {
        let value = exercise.wrappedValue
        let measurement = exercises.byId[value.exerciseId]?.measurement ?? "reps"
        return Section {
            Toggle("Session (time block)", isOn: Binding(
                get: { exercise.wrappedValue.isSession },
                set: { on in
                    exercise.wrappedValue.kind = on ? "session" : "sets"
                    // The other sets stay until save, so switching back restores them.
                    if on, exercise.wrappedValue.sets.isEmpty {
                        exercise.wrappedValue.sets = [DraftSet(value: WorkoutSet())]
                    }
                }
            ))
            if value.isSession {
                sessionFields(exercise)
                if value.sets.count > 1 {
                    Text("A session is saved with the first set only.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(Array(exercise.sets.enumerated()), id: \.element.wrappedValue.id) { item in
                    setRow(item.element, number: item.offset + 1, measurement: measurement, sequence: value.sequence)
                }
                .onDelete { offsets in exercise.wrappedValue.sets.remove(atOffsets: offsets) }

                Button("Add set", systemImage: "plus") {
                    let template = exercise.wrappedValue.sets.last?.value ?? WorkoutSet()
                    exercise.wrappedValue.sets.append(DraftSet(value: template))
                }
                .disabled(value.sets.count >= WorkoutDraft.maxSets)
            }

            TextField("Variant (optional)", text: exercise.variant.orEmpty)

                .maxLength(exercise.variant.orEmpty, 200)
            TextField("Exercise note", text: exercise.notes, axis: .vertical)
                .keyboardDone()
                .maxLength(exercise.notes, 1000)
        } header: {
            HStack {
                Text(comboTitle(value))
                Spacer()
                Menu {
                    Button("workoutEditor.moveUp", systemImage: "arrow.up") { move(value.id, by: -1) }
                        .disabled(draft.exercises.first?.id == value.id)
                    Button("workoutEditor.moveDown", systemImage: "arrow.down") { move(value.id, by: 1) }
                        .disabled(draft.exercises.last?.id == value.id)
                    Button("Remove from workout", systemImage: "trash", role: .destructive) {
                        draft.exercises.removeAll { $0.id == value.id }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                }
                .accessibilityLabel(Text("More"))
            }
            .textCase(nil)
        }
    }

    private func sessionFields(_ exercise: Binding<DraftExercise>) -> some View {
        let set = Binding(
            get: { exercise.wrappedValue.sets.first?.value ?? WorkoutSet() },
            set: { new in
                if exercise.wrappedValue.sets.isEmpty {
                    exercise.wrappedValue.sets = [DraftSet(value: new)]
                } else {
                    exercise.wrappedValue.sets[0].value = new
                }
            }
        )
        return Group {
            DurationField("common.time", wholeSeconds: set.durationSeconds)
            IntField("Attempts", value: set.attempts, limit: Limits.attempts)
            TextField("Note (optional)", text: set.notes, axis: .vertical)
                .keyboardDone()
                .maxLength(set.notes, 500)
        }
    }

    private func comboTitle(_ exercise: DraftExercise) -> String {
        let ids = exercise.sequence.count > 1 ? exercise.sequence : [exercise.exerciseId]
        return ids.map { exercises.name($0) }.joined(separator: " → ")
    }

    private func setRow(_ set: Binding<DraftSet>, number: Int, measurement: String, sequence: [String]) -> some View {
        NavigationLink {
            SetEditorView(set: set.value, measurement: measurement, number: number, sequence: sequence, nameOf: { exercises.name($0) }, measurementOf: { exercises.byId[$0]?.measurement ?? "reps" })
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "\(number).")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .leading)
                Text(SetFormat.summary(set.wrappedValue.value, addedWeight: measurement != "reps_weight"))
                Spacer()
                if set.wrappedValue.value.isWarmup { Tag("Warm-up", color: .orange) }
            }
        }
    }

    private func move(_ id: String, by offset: Int) {
        guard let index = draft.exercises.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard draft.exercises.indices.contains(target) else { return }
        draft.exercises.swapAt(index, target)
    }

    private func save() async {
        if let message = draft.validationError {
            error = message
            return
        }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let person = appState.activePersonId
            let workout: Workout
            if let workoutId {
                workout = try await APIClient.shared.updateWorkout(workoutId, draft.input(id: workoutId), person: person)
            } else {
                workout = try await APIClient.shared.createWorkout(draft.input(id: createId), person: person)
            }
            saved += 1
            Analytics.send(workoutId == nil ? "Workout.created" : "Workout.edited")
            onSaved(workout)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One set: result fields for the exercise's measurement, load, intensity, notes.
struct SetEditorView: View {
    @Binding var set: WorkoutSet
    let measurement: String
    let number: Int
    var sequence: [String] = []
    var nameOf: (String) -> String = { $0 }
    var measurementOf: (String) -> String = { _ in "reps" }

    var body: some View {
        Form {
            Section("Result") {
                if sequence.count > 1 {
                    ForEach(Array(sequence.enumerated()), id: \.offset) { index, id in
                        let field = SetField.forMeasurement(measurementOf(id))
                        let label = nameOf(id)
                        stepField(label: label, field: field, index: index)
                    }
                } else {
                switch measurement {
                case "hold":
                    DurationField("Hold time", seconds: $set.holdSeconds)
                case "reps_weight":
                    IntField("Reps", value: $set.reps, limit: Limits.reps)
                    DecimalField("workout.loadWeight", value: $set.weightKg, unit: "kg", limit: Limits.loadKg)
                case "distance_time":
                    DecimalField("Distance", value: $set.distanceM, unit: "m", limit: Limits.distanceM)
                    DurationField("common.time", wholeSeconds: $set.durationSeconds)
                default:
                    IntField("Reps", value: $set.reps, limit: Limits.reps)
                }
                }
                Toggle("Warm-up set", isOn: $set.isWarmup)
            }

            Section {
                if measurement != "reps_weight" {
                    DecimalField("Added weight", value: $set.weightKg, unit: "kg", limit: Limits.loadKg)
                }
                Picker("Assistance", selection: $set.assistance) {
                    ForEach(Labels.assistance, id: \.self) { value in
                        Text(Labels.assistance(value)).tag(value)
                    }
                }
                if set.assistance != "none" {
                    TextField("Assistance details (e.g. green band)", text: $set.assistanceNote)
                        .maxLength($set.assistanceNote, 200)
                }
            } header: {
                Text("Load")
            } footer: {
                Text("Added weight is load on top of body weight (belt, vest).")
            }

            Section {
                DecimalField("RPE", value: $set.rpe, limit: Limits.rpe)
                IntField("RIR", value: $set.rir, limit: Limits.rir)
                DurationField("Rest after set", wholeSeconds: restSeconds)
            } header: {
                Text("Intensity")
            } footer: {
                Text("RPE 0–10 (effort), RIR 0–10 (reps in reserve).")
            }

            Section("More") {
                if measurement != "reps" && measurement != "reps_weight" {
                    IntField("Reps", value: $set.reps, limit: Limits.reps)
                }
                if measurement != "hold" {
                    DurationField("Hold time", seconds: $set.holdSeconds)
                }
                TextField("Note", text: $set.notes, axis: .vertical)
                    .keyboardDone()
                    .maxLength($set.notes, 500)
            }
        }
        .navigationTitle(String(localized: "Set \(number)"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: set.steps) { _, _ in
            set.applySteps(sequence: sequence)
        }
    }

    /// The rest limit of the server is lower than the general duration limit.
    private var restSeconds: Binding<Int?> {
        Binding(
            get: { set.restSeconds },
            set: { new in set.restSeconds = new.map { Limits.restSeconds.clamp(Double($0)).safeInt } }
        )
    }

    @ViewBuilder
    private func stepField(label: String, field: SetField, index: Int) -> some View {
        let step = set.steps[safe: index] ?? WorkoutSetStep(exerciseId: sequence[safe: index] ?? "")
        switch field {
        case .hold:
            DurationField(LocalizedStringKey(label), seconds: Binding(
                get: { step.holdSeconds },
                set: { updateStep(index: index, field: field, hold: $0) }
            ))
        case .duration:
            DurationField(LocalizedStringKey(label), wholeSeconds: Binding(
                get: { step.durationSeconds },
                set: { updateStep(index: index, field: field, duration: $0) }
            ))
        default:
            IntField(LocalizedStringKey(label), value: Binding(
                get: { step.reps },
                set: { updateStep(index: index, field: field, reps: $0) }
            ), limit: Limits.reps)
        }
    }

    private func updateStep(index: Int, field: SetField, reps: Int? = nil, hold: Double? = nil, duration: Int? = nil) {
        var steps = set.steps
        if steps.isEmpty {
            steps = sequence.map { WorkoutSet.defaultStep($0, measurementOf($0), hint: set) }
            // defaultStep(hint: WorkoutSet) fills last only; for editing, start from last-value on last step.
        }
        while steps.count < sequence.count {
            let id = sequence[steps.count]
            steps.append(WorkoutSetStep(exerciseId: id))
        }
        guard steps.indices.contains(index) else { return }
        switch field {
        case .hold: steps[index].holdSeconds = hold
        case .duration: steps[index].durationSeconds = duration
        default: steps[index].reps = reps
        }
        set.steps = steps
        set.applySteps(sequence: sequence)
    }
}
