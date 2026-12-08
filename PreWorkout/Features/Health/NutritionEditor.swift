import SwiftUI

/// Local draft of one day's PreWorkout totals; nothing is sent until the
/// sheet's explicit Save (or Delete values) submits it.
struct NutritionEditor: Identifiable {
    let id = UUID()
    var date: Date
    var kcal: Double?
    var protein: Double?
    var fat: Double?
    var carbs: Double?
    /// No PreWorkout values for the day yet (title "Add entry").
    var isNewDay: Bool
    /// Only a brand-new entry may pick its day; an opened day keeps its date
    /// (moving the date would also move the weight of the day's row).
    var allowsDateChange: Bool
}

struct NutritionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: NutritionEditor
    var onSave: (NutritionEditor) async -> String?
    @State private var saving = false
    @State private var error: String?
    @State private var confirmingDelete = false

    private var hasAnyValue: Bool {
        draft.kcal != nil || draft.protein != nil
            || draft.fat != nil || draft.carbs != nil
    }

    private var invalidLimit: NumericLimit? {
        if let kcal = draft.kcal, !Limits.goalKcal.contains(kcal) {
            return Limits.goalKcal
        }
        for value in [draft.protein, draft.fat, draft.carbs] {
            if let value, !Limits.goalMacroGrams.contains(value) {
                return Limits.goalMacroGrams
            }
        }
        return nil
    }

    private var canSave: Bool { hasAnyValue && invalidLimit == nil }

    /// Why the save bar is disabled (the Fields/BottomSaveBar pattern).
    private var saveMessage: String? {
        if let invalidLimit { return invalidLimit.message }
        return hasAnyValue ? nil : String(localized: "Enter at least one value to save.")
    }

    private var windowStart: Date {
        // The list window of NutritionDaysView (60 days back from today).
        Calendar.current.date(byAdding: .day, value: -60, to: Date()) ?? Date()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if draft.allowsDateChange {
                        DatePicker("Date", selection: $draft.date, in: windowStart...Date(), displayedComponents: .date)
                    } else {
                        LabeledContent("Date") {
                            Text(verbatim: DayString.label(DayString.string(from: draft.date)))
                        }
                    }
                    DecimalField("Calories", value: $draft.kcal, unit: "kcal", limit: Limits.goalKcal)
                    DecimalField("Protein", value: $draft.protein, unit: "g", limit: Limits.goalMacroGrams)
                    DecimalField("nutrition.fatGoalField", value: $draft.fat, unit: "g", limit: Limits.goalMacroGrams)
                    DecimalField("Carbs", value: $draft.carbs, unit: "g", limit: Limits.goalMacroGrams)
                }
                if let error {
                    Section {
                        ErrorText(message: error)
                    }
                }
                if !draft.isNewDay {
                    Section {
                        Button("Delete values", role: .destructive) {
                            confirmingDelete = true
                        }
                    }
                }
            }
            .navigationTitle(draft.isNewDay ? String(localized: "Add entry") : String(localized: "Edit entry"))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(
                title: "Save",
                message: saveMessage,
                isEnabled: canSave,
                isSaving: saving
            ) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .confirmationDialog(
                "Delete this day's values?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                // Clears only the day's nutrition fields (explicit nulls), so
                // a weight logged the same day stays — like clearing a weight
                // in WeightView, not deleting the whole diary row.
                Button("Delete values", role: .destructive) { deleteValues() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone.")
            }
        }
        .appSheet()
    }

    private func save() {
        guard canSave, !saving else { return }
        saving = true
        error = nil
        Task {
            if let message = await onSave(draft) {
                error = message
                saving = false
            } else {
                dismiss()
            }
        }
    }

    private func deleteValues() {
        guard !saving else { return }
        saving = true
        error = nil
        var cleared = draft
        cleared.kcal = nil
        cleared.protein = nil
        cleared.fat = nil
        cleared.carbs = nil
        Task {
            if let message = await onSave(cleared) {
                error = message
                saving = false
            } else {
                dismiss()
            }
        }
    }
}
