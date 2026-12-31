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
    /// What the day already had when the form was filled in.
    private(set) var logged = NutritionValues()
    /// "Delete values": clears the whole day, whatever it holds by now.
    var deletesAll = false

    init(date: Date, logged: NutritionValues?, allowsDateChange: Bool) {
        self.date = date
        self.allowsDateChange = allowsDateChange
        isNewDay = logged == nil
        self.logged = logged ?? NutritionValues()
        values = self.logged
    }

    var values: NutritionValues {
        get { NutritionValues(kcal: kcal, protein: protein, fat: fat, carbs: carbs) }
        set {
            kcal = newValue.kcal
            protein = newValue.protein
            fat = newValue.fat
            carbs = newValue.carbs
        }
    }

    /// Another day was picked: its logged values fill the form, typed ones stay.
    mutating func showDay(_ day: NutritionValues?) {
        let new = day ?? NutritionValues()
        func pick(_ typed: Double?, _ before: Double?, _ now: Double?) -> Double? {
            typed != nil && typed != before ? typed : now
        }
        values = NutritionValues(
            kcal: pick(kcal, logged.kcal, new.kcal), protein: pick(protein, logged.protein, new.protein),
            fat: pick(fat, logged.fat, new.fat), carbs: pick(carbs, logged.carbs, new.carbs)
        )
        logged = new
        isNewDay = day == nil
    }

    /// The totals to save, given what the day holds now: fields the user left alone
    /// keep the current value, which may have arrived after the form opened.
    func totals(over current: NutritionValues?) -> NutritionValues {
        if deletesAll { return NutritionValues() }
        let now = current ?? NutritionValues()
        func pick(_ typed: Double?, _ before: Double?, _ now: Double?) -> Double? {
            typed == before ? now ?? typed : typed
        }
        return NutritionValues(
            kcal: pick(kcal, logged.kcal, now.kcal), protein: pick(protein, logged.protein, now.protein),
            fat: pick(fat, logged.fat, now.fat), carbs: pick(carbs, logged.carbs, now.carbs)
        )
    }
}

struct NutritionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: NutritionEditor
    /// Values already logged on a day (YYYY-MM-DD).
    var loggedOn: @MainActor (String) -> NutritionValues?
    var onSave: (NutritionEditor) async -> String?
    @State private var saving = false
    @State private var error: String?
    @State private var confirmingDelete = false
    @State private var confirmDiscard = false

    private var isDirty: Bool { draft.values != draft.logged }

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
                } footer: {
                    if draft.allowsDateChange && !draft.isNewDay {
                        Text("This day already has values. Saving replaces them with the ones above.")
                    }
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
            .onChange(of: draft.date) { _, date in
                draft.showDay(loggedOn(DayString.string(from: date)))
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
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                }
            }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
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
        cleared.values = NutritionValues()
        cleared.deletesAll = true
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
