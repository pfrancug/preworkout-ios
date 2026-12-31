import SwiftUI

/// Sheet: create or edit a custom exercise.
struct ExerciseEditorView: View {
    /// nil = new custom exercise
    let exercise: Exercise?

    @Environment(ExerciseStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var input: ExerciseInput
    @State private var muscles: String
    @State private var musclesPrimary: String
    @State private var equipment: String
    @State private var variants: String
    @State private var picking: ChainSlot?
    @State private var saving = false
    @State private var error: String?
    @State private var saved = 0
    @State private var original: ExerciseInput
    @State private var confirmDiscard = false

    private enum ChainSlot: String, Identifiable {
        case prev, next
        var id: String { rawValue }
    }

    init(exercise: Exercise?) {
        self.exercise = exercise
        let input = exercise.map(ExerciseInput.init) ?? ExerciseInput()
        _input = State(initialValue: input)
        _original = State(initialValue: input)
        _muscles = State(initialValue: input.muscles.joined(separator: ", "))
        _musclesPrimary = State(initialValue: input.musclesPrimary.joined(separator: ", "))
        _equipment = State(initialValue: input.equipment.joined(separator: ", "))
        _variants = State(initialValue: input.variants.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("common.name", text: $input.name)
                        .maxLength($input.name, 120)
                    Picker("Type", selection: $input.modality) {
                        ForEach(Labels.modalities, id: \.self) { Text(Labels.modality($0)).tag($0) }
                    }
                    Picker("Category", selection: $input.category) {
                        ForEach(Labels.categories, id: \.self) { Text(Labels.category($0)).tag($0) }
                    }
                    Picker("Level", selection: $input.difficulty) {
                        Text("Not set").tag(String?.none)
                        ForEach(Labels.difficulties, id: \.self) { Text(Labels.difficulty($0)).tag(Optional($0)) }
                    }
                    Picker("Measurement", selection: $input.measurement) {
                        ForEach(Labels.measurements, id: \.self) { Text(Labels.measurement($0)).tag($0) }
                    }
                }

                Section {
                    TextField("All muscles", text: $muscles, axis: .vertical)
                        .keyboardDone()
                    TextField("Primary muscles", text: $musclesPrimary, axis: .vertical)
                        .keyboardDone()
                    TextField("Equipment", text: $equipment, axis: .vertical)
                        .keyboardDone()
                } header: {
                    Text("Muscles and equipment")
                } footer: {
                    Text("Separate with commas, e.g. lats, biceps.")
                }

                Section {
                    TextField("Family (e.g. pull-up)", text: $input.family.orEmpty)
                        .maxLength($input.family.orEmpty, 120)
                    chainRow("Easier", id: input.prevExerciseId, slot: .prev)
                    chainRow("Harder", id: input.nextExerciseId, slot: .next)
                } header: {
                    Text("Progression")
                }

                Section {
                    TextField("One variant per line", text: $variants, axis: .vertical)
                        .keyboardDone()
                        .lineLimit(2...8)
                } header: {
                    Text("Variants")
                }

                Section("Description") {
                    TextField("Technique, cues (Markdown)", text: $input.description, axis: .vertical)
                        .keyboardDone()
                        .lineLimit(4...14)
                        .maxLength($input.description, 2000)
                }

                if exercise != nil {
                    Section {
                        Toggle("exercise.archivedToggle", isOn: $input.archived)
                    } footer: {
                        Text("An archived exercise stays in your history but no longer appears in pickers.")
                    }
                }

                if input.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        Text("Enter an exercise name to save.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let error {
                    Section { ErrorText(message: error) }
                }
            }
            .navigationTitle(exercise == nil ? Text("New exercise") : Text("Edit exercise"))
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .bold()
                            .disabled(input.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .sheet(item: $picking) { slot in
                ExercisePickerView { picked in
                    switch slot {
                    case .prev: input.prevExerciseId = picked.id
                    case .next: input.nextExerciseId = picked.id
                    }
                }
            }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
            .sensoryFeedback(.success, trigger: saved)
            .task { await store.loadIfNeeded() }
        }
    }

    private func chainRow(_ title: LocalizedStringKey, id: String?, slot: ChainSlot) -> some View {
        HStack {
            Button {
                picking = slot
            } label: {
                LabeledContent(title) {
                    Text(id.map(store.name) ?? String(localized: "None"))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.primary)
            if id != nil {
                Button {
                    switch slot {
                    case .prev: input.prevExerciseId = nil
                    case .next: input.nextExerciseId = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Clear"))
            }
        }
    }

    private var isDirty: Bool {
        input != original
            || muscles != original.muscles.joined(separator: ", ")
            || musclesPrimary != original.musclesPrimary.joined(separator: ", ")
            || equipment != original.equipment.joined(separator: ", ")
            || variants != original.variants.joined(separator: "\n")
    }

    private static func list(_ raw: String, separator: Character) -> [String] {
        raw.split(separator: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func save() async {
        var body = input
        body.name = input.name.trimmingCharacters(in: .whitespaces)
        body.muscles = Self.list(muscles, separator: ",")
        body.musclesPrimary = Self.list(musclesPrimary, separator: ",")
        // Primary muscles are a subset of all muscles.
        for muscle in body.musclesPrimary where !body.muscles.contains(muscle) { body.muscles.append(muscle) }
        body.equipment = Self.list(equipment, separator: ",")
        body.variants = Self.list(variants, separator: "\n")
        body.family = body.family?.trimmingCharacters(in: .whitespaces)
        if body.family?.isEmpty == true { body.family = nil }

        if let message = body.limitError {
            error = message
            return
        }
        if let id = exercise?.id, body.prevExerciseId == id || body.nextExerciseId == id {
            error = String(localized: "An exercise can't link to itself.")
            return
        }

        saving = true
        error = nil
        defer { saving = false }
        do {
            let result: Exercise
            if let id = exercise?.id {
                result = try await APIClient.shared.updateExercise(id, body)
            } else {
                result = try await APIClient.shared.createExercise(body)
            }
            store.upsert(result)
            saved += 1
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension ExerciseInput {
    /// Localized message when the server's `exerciseInputSchema` would refuse the input.
    var limitError: String? {
        if name.count > 120 { return String(localized: "The name can be at most 120 characters.") }
        if [muscles, musclesPrimary, equipment, variants].contains(where: { $0.count > 20 }) {
            return String(localized: "Each list can have at most 20 items.")
        }
        if (muscles + musclesPrimary + equipment).contains(where: { $0.count > 60 }) {
            return String(localized: "A muscle or equipment name can be at most 60 characters.")
        }
        if variants.contains(where: { $0.count > 200 }) {
            return String(localized: "A variant can be at most 200 characters.")
        }
        if (family?.count ?? 0) > 120 { return String(localized: "The family can be at most 120 characters.") }
        if description.count > 2000 { return String(localized: "The description can be at most 2000 characters.") }
        return nil
    }
}
