import SwiftUI

/// Daily kcal and macros: the PreWorkout diary next to what other apps logged in
/// Apple Health. With the "Keep both" priority a day with different values gets
/// a conflict icon. Tapping a day (or +) edits the PreWorkout values of the day;
/// the sheet keeps a local draft until its explicit Save/Delete.
struct NutritionDaysView: View {
    @Environment(AppState.self) private var appState
    @State private var rows: [DiaryRow] = []
    @State private var healthDays: [HealthDay] = []
    @State private var loaded = false
    @State private var loadError: String?
    @State private var editor: NutritionEditor?
    @State private var diaryConflict: SyncConflictResolution.DiaryPair?
    @AppStorage(AppSettings.healthPriorityKey) private var priority: HealthPriority = .keepBoth

    private static let days = 60

    private struct DayItem: Identifiable {
        let date: String
        let app: NutritionValues?
        let health: NutritionValues?
        /// Any diary row of the day carries the server sync-conflict flag.
        let syncConflict: Bool
        var id: String { date }

        var conflict: Bool {
            guard let app, let health else { return false }
            return !app.matches(health)
        }
    }

    var body: some View {
        List {
            if showsInitialLoading {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if showsInitialError {
                Section {
                    if let loadError {
                        LoadErrorBanner(message: loadError, retry: load)
                    }
                }
            } else {
            if let loadError {
                Section {
                    LoadErrorBanner(message: loadError, retry: load)
                }
            }
            Section {
                if items.isEmpty {
                    Text("No diary entries yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        Button {
                            if let pair = diaryConflictPair(for: item) {
                                diaryConflict = pair
                            } else {
                                editor = editor(for: item)
                            }
                        } label: {
                            row(item)
                        }
                        .foregroundStyle(.primary)
                    }
                }
            } footer: {
                Text("PreWorkout shows your diary values, Health shows entries from other apps in Apple Health. With the “Keep both” priority, a day with different values gets a conflict icon.")
            }
            }
        }
        .navigationTitle("Nutrition")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add entry", systemImage: "plus") {
                    editor = NutritionEditor(
                        date: Date(),
                        kcal: nil, protein: nil, fat: nil, carbs: nil,
                        isNewDay: true,
                        allowsDateChange: true
                    )
                }
            }
        }
        .sheet(item: $editor) { item in
            NutritionEditorSheet(draft: item) { saved in
                await save(saved)
            }
        }
        .sheet(item: $diaryConflict) { pair in
            SyncConflictResolutionSheet(
                first: .diary(pair.first),
                second: .diary(pair.second),
                onKeepFirst: { await resolveDiaryConflict(keepId: pair.first.id, dropId: pair.second.id) },
                onKeepSecond: { await resolveDiaryConflict(keepId: pair.second.id, dropId: pair.first.id) }
            )
        }
        .task {
            if !loaded { await load() }
        }
        .screenRefresh(
            loadOnAppear: false,
            refresh: load,
            pullToRefresh: {
                await HealthSync.shared.sync(reason: "nutrition")
                await load()
            },
            onHealthSync: load
        )
    }

    /// Cached/fetched days are shown as soon as any exists; loading and
    /// error+retry only replace the list when there is nothing cached.
    private var showsInitialLoading: Bool { !loaded && items.isEmpty }
    private var showsInitialError: Bool { loaded && items.isEmpty && loadError != nil }

    private func row(_ item: DayItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: DayString.short(item.date))
                    .font(.headline)
                Spacer()
                if item.syncConflict {
                    SyncConflictBadge()
                }
                if item.conflict && priority == .keepBoth {
                    HealthConflictIcon()
                }
            }
            if let app = item.app {
                valuesLine("PreWorkout", app, color: .accentColor)
            }
            if let health = item.health {
                valuesLine("Health", health, color: .cyan)
            }
        }
        .padding(.vertical, 2)
    }

    private func valuesLine(_ source: String, _ values: NutritionValues, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: source)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
            Text(verbatim: NutritionText.summary(values))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private var items: [DayItem] {
        guard let start = Calendar.current.date(byAdding: .day, value: -Self.days, to: Date()) else { return [] }
        let from = DayString.string(from: start)
        var byDay: [String: [DiaryRow]] = [:]
        for row in rows {
            let day = String(row.date.prefix(10))
            if day >= from { byDay[day, default: []].append(row) }
        }
        var health: [String: NutritionValues] = [:]
        for day in healthDays where day.date >= from {
            if let values = NutritionValues(day: day) { health[day.date] = values }
        }
        return Set(byDay.keys).union(health.keys)
            .sorted(by: >)
            .compactMap { day in
                let dayRows = byDay[day] ?? []
                let app = NutritionValues.diary(dayRows)
                let fromHealth = health[day]
                guard app != nil || fromHealth != nil else { return nil }
                return DayItem(
                    date: day, app: app, health: fromHealth,
                    syncConflict: dayRows.contains(where: \.hasSyncConflict)
                )
            }
    }

    private func load() async {
        let person = appState.activePersonId
        let healthPerson = HealthSync.syncPersonId() ?? person
        if rows.isEmpty, let cached: [DiaryRow] = DiskCache.read("diary", person: person) {
            rows = cached
        }
        if healthDays.isEmpty, let cached: [HealthDay] = DiskCache.read("health-days", person: healthPerson) {
            healthDays = cached
        }
        // On failure keep the cached/current rows and days untouched.
        var failure: String?
        do {
            rows = try await APIClient.shared.diary(person: person)
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        if healthPerson == person,
           let start = Calendar.current.date(byAdding: .day, value: -Self.days, to: Date()) {
            do {
                healthDays = try await APIClient.shared.healthDays(
                    person: person,
                    from: DayString.string(from: start),
                    to: DayString.today
                )
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        loadError = failure
        loaded = true
    }

    private func editor(for item: DayItem) -> NutritionEditor {
        NutritionEditor(
            date: DayString.date(from: item.date) ?? Date(),
            kcal: item.app?.kcal, protein: item.app?.protein,
            fat: item.app?.fat, carbs: item.app?.carbs,
            isNewDay: item.app == nil,
            allowsDateChange: false
        )
    }

    /// The flagged row of a conflict day and its divergent twin, when both
    /// are in the loaded rows; otherwise the day tap keeps editing.
    private func diaryConflictPair(for item: DayItem) -> SyncConflictResolution.DiaryPair? {
        guard item.syncConflict,
              let flagged = rows.first(where: {
                  String($0.date.prefix(10)) == item.date && $0.hasSyncConflict
              })
        else { return nil }
        return SyncConflictResolution.diaryPair(in: rows, recordId: flagged.id)
    }

    /// Server-first resolution for the sheet: only a successful answer
    /// rewrites the local rows (keeper-only, marker cleared); a failure
    /// returns the message for the sheet and leaves `rows` untouched.
    private func resolveDiaryConflict(keepId: Int, dropId: Int) async -> String? {
        let person = appState.activePersonId
        do {
            rows = try await SyncConflictResolution.resolveDiary(rows: rows, dropId: dropId) {
                try await APIClient.shared.resolveDiarySyncConflict(
                    person: person, keepId: keepId, dropId: dropId
                )
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Explicit save/delete of one day's PreWorkout totals. A day can hold
    /// several diary rows and the screen shows their sum, so the older
    /// nutrition rows are cleared first and the totals land on the latest
    /// row (the same target HealthSync writes its day patch to); with no row
    /// the server merges/creates by date. Returns nil on success, else the
    /// error to show in the sheet.
    private func save(_ draft: NutritionEditor) async -> String? {
        let person = appState.activePersonId
        let day = DayString.string(from: draft.date)
        let dayRows = rows.filter { String($0.date.prefix(10)) == day }
        let targetId = dayRows.filter { $0.id > 0 }.max { $0.id < $1.id }?.id
        let otherIds = dayRows
            .filter { $0.hasNutrition && $0.id > 0 && $0.id != targetId }
            .map(\.id)
        let newValues = NutritionValues(
            kcal: draft.kcal, protein: draft.protein, fat: draft.fat, carbs: draft.carbs
        )
        do {
            for id in otherIds {
                try await APIClient.shared.saveDiaryNutrition(
                    id: id, date: day, kcal: nil, protein: nil, fat: nil, carbs: nil,
                    person: person
                )
            }
            try await APIClient.shared.saveDiaryNutrition(
                id: targetId, date: day,
                kcal: newValues.kcal, protein: newValues.protein,
                fat: newValues.fat, carbs: newValues.carbs,
                person: person
            )
        } catch {
            return error.localizedDescription
        }
        await load()
        applyLocalSave(day: day, targetId: targetId, otherIds: otherIds, values: newValues)
        return nil
    }

    /// Shows the just-saved totals right away. A queued (offline) write is not
    /// in the cached diary yet, so the reload above may have fallen back to
    /// that cache; the next refresh (or the outbox flush) replaces this.
    private func applyLocalSave(day: String, targetId: Int?, otherIds: [Int], values: NutritionValues) {
        func withMacros(_ row: DiaryRow, _ newValues: NutritionValues) -> DiaryRow {
            DiaryRow(
                id: row.id, date: row.date, weight: row.weight, source: row.source,
                healthWeight: row.healthWeight,
                kcal: newValues.kcal, protein: newValues.protein,
                fat: newValues.fat, carbs: newValues.carbs,
                clientUuid: row.clientUuid, contentHash: row.contentHash,
                syncConflictAt: row.syncConflictAt
            )
        }
        for id in otherIds {
            if let index = rows.firstIndex(where: { $0.id == id }) {
                rows[index] = withMacros(rows[index], NutritionValues())
            }
        }
        if let targetId, let index = rows.firstIndex(where: { $0.id == targetId }) {
            rows[index] = withMacros(rows[index], values)
        } else if let index = rows.lastIndex(where: { String($0.date.prefix(10)) == day }) {
            // No server id yet: patch the latest placeholder row of the day
            // (the server's by-date target), leaving earlier rows untouched.
            rows[index] = withMacros(rows[index], values)
        } else {
            rows.append(DiaryRow(
                id: 0, date: day, weight: nil, source: .app, healthWeight: nil,
                kcal: values.kcal, protein: values.protein,
                fat: values.fat, carbs: values.carbs
            ))
        }
    }
}

/// Orange warning shown on a day where PreWorkout and Health disagree.
struct HealthConflictIcon: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityLabel(Text("Conflict with Apple Health"))
    }
}

enum NutritionText {
    /// "2100 kcal · B 150 · W 200 · T 70"
    static func summary(_ values: NutritionValues) -> String {
        var parts: [String] = []
        if let kcal = values.kcal { parts.append("\(kcal.short(0)) kcal") }
        if let protein = values.protein { parts.append(String(localized: "P \(protein.short(0))")) }
        if let carbs = values.carbs { parts.append(String(localized: "C \(carbs.short(0))")) }
        if let fat = values.fat { parts.append(String(localized: "F \(fat.short(0))")) }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }
}

/// Local draft of one day's PreWorkout totals; nothing is sent until the
/// sheet's explicit Save (or Delete values) submits it.
private struct NutritionEditor: Identifiable {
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

private struct NutritionEditorSheet: View {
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
