import Charts
import SwiftUI

/// Weight history: chart, add/edit, and two-way Apple Health sync.
struct WeightView: View {
    @Environment(AppState.self) private var appState
    @State private var rows: [DiaryRow] = []
    @State private var range: WeightRange = .months6
    @State private var editor: WeightEditor?
    @State private var diaryConflict: SyncConflictResolution.DiaryPair?
    @State private var pendingDelete: DiaryRow?
    @State private var error: String?
    @State private var loadError: String?
    @State private var health = HealthWeightSync.shared
    @State private var healthSync = HealthSync.shared
    @State private var loaded = false
    @State private var loadedPerson: String?
    @State private var visibleEntryCount = 10

    private var weighIns: [DiaryRow] {
        WeightLogic.weighIns(in: rows)
    }

    private var visible: [DiaryRow] {
        WeightLogic.visible(in: weighIns, range: range)
    }

    /// Apple Health on this phone belongs to the account owner.
    private var isHealthOwner: Bool {
        HealthSync.isAvailable && HealthSync.syncPersonId() == appState.activePersonId
    }

    var body: some View {
        List {
            if let loadError {
                Section {
                    LoadErrorBanner(message: loadError) { await load() }
                }
            }
            if rows.isEmpty && !loaded {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if !rows.isEmpty || loadError == nil {
                content
            }
        }
        .navigationTitle("weight.bodyWeight")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add weight", systemImage: "plus") {
                    editor = WeightEditor(row: nil)
                }
            }
        }
        .sheet(item: $editor) { item in
            WeightEditorSheet(editor: item) { date, weight, row in
                await save(date: date, weight: weight, opened: row)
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
        .confirmationDialog(
            "Delete this entry?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { row in
            if row.hasBothWeights {
                Button("Delete from app", role: .destructive) {
                    Task { await delete(row, clearing: .app) }
                }
                Button("Delete from Health", role: .destructive) {
                    Task { await delete(row, clearing: .health) }
                }
                Button("Delete both", role: .destructive) {
                    Task { await delete(row, clearing: .both) }
                }
            } else {
                Button("Delete", role: .destructive) {
                    Task { await delete(row, clearing: .both) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            if row.hasBothWeights {
                Text("This day has a weight from the app and from Health.")
            } else {
                Text("This can't be undone.")
            }
        }
        .alert("Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .task(id: appState.activePersonId) {
            if !loaded || loadedPerson != appState.activePersonId { await load() }
        }
        .screenRefresh(
            loadOnAppear: false,
            refresh: { await load() },
            pullToRefresh: { await load(sync: true) },
            onOutboxFlushed: { await load() },
            onHealthSync: refreshRows
        )
    }

    @ViewBuilder
    private var content: some View {
        Section {
            Picker("Range", selection: $range) {
                ForEach(WeightRange.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            chart
        }

        if isHealthOwner {
            Section {
                if healthSync.isConnected {
                    Button {
                        Task { await syncHealth() }
                    } label: {
                        Label("Sync with Apple Health", systemImage: "heart")
                    }
                    .disabled(health.busy)
                    syncProgress
                } else {
                    Button {
                        Task { await connectHealth() }
                    } label: {
                        Label("Connect to Apple Health", systemImage: "heart")
                    }
                    .disabled(health.busy)
                }
                if let message = health.lastError ?? healthSync.lastError {
                    ErrorText(message: message)
                }
            } footer: {
                Text("Weight, calories, macros, steps and workouts sync with Apple Health both ways, automatically. Synced data is stored in your PreWorkout account; apps you connect to the account, such as AI assistants, can read it. It is not used for advertising.")
            }
        }

        Section {
            if weighIns.isEmpty {
                Text("No weight entries yet")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(weighIns.reversed().prefix(visibleEntryCount)), id: \.rowKey) { row in
                    Button {
                        if row.hasSyncConflict,
                           let pair = SyncConflictResolution.diaryPair(in: rows, recordId: row.id) {
                            diaryConflict = pair
                        } else {
                            editor = WeightEditor(row: row)
                        }
                    } label: {
                        WeightEntryRow(row: row)
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            pendingDelete = row
                        }
                    }
                }
                if weighIns.count > visibleEntryCount {
                    Button("Show more") {
                        visibleEntryCount += 20
                    }
                }
            }
        } header: {
            Text("Entries")
        }
    }

    @ViewBuilder
    private var syncProgress: some View {
        if let progress = health.progress {
            VStack(alignment: .leading, spacing: 8) {
                if progress.phase == .done {
                    Label("Synced", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if progress.phase == .paused {
                    Label(
                        "Paused. It will resume when you return to the app",
                        systemImage: "pause.circle"
                    )
                    .foregroundStyle(.secondary)
                    if progress.total > 0 {
                        ProgressView(value: progress.fraction)
                        Text(WeightLogic.progressLabel(progress))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else if progress.total > 0 {
                    ProgressView(value: progress.fraction)
                    Text(WeightLogic.progressLabel(progress))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(WeightLogic.progressLabel(progress))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var chart: some View {
        let data = buckets
        if data.isEmpty {
            ContentUnavailableView {
                Label("Not enough entries for a chart", systemImage: "chart.line.uptrend.xyaxis")
            } description: {
                Text("Add a weight or connect Health to import earlier measurements.")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        } else {
            let showPoints = WeightLogic.showsPoints(dataCount: data.count)
            let summary = WeightLogic.chartSummary(data, visible: visible, granularity: range.granularity)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(summary.kg.short()) kg")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                Chart {
                    if range.granularity != .day, data.count >= 2 {
                        ForEach(data) { bucket in
                            AreaMark(
                                x: .value(String(localized: "Date"), bucket.date),
                                yStart: .value(String(localized: "weight.bodyWeight"), bucket.low),
                                yEnd: .value(String(localized: "weight.bodyWeight"), bucket.high)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(LV.ember.opacity(0.15))
                        }
                    }
                    if data.count >= 2 {
                        ForEach(data) { bucket in
                            LineMark(
                                x: .value(String(localized: "Date"), bucket.date),
                                y: .value(String(localized: "weight.bodyWeight"), bucket.trend)
                            )
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .foregroundStyle(LV.ember)
                        }
                    }
                    if showPoints {
                        ForEach(WeightLogic.plotPoints(data)) { point in
                            PointMark(
                                x: .value(String(localized: "Date"), point.date),
                                y: .value(String(localized: "weight.bodyWeight"), point.kg)
                            )
                            .symbolSize(point.source == .app ? 22 : 16)
                            .foregroundStyle(by: .value(String(localized: "Source"), point.sourceTitle))
                            .symbol(Circle())
                        }
                    }
                }
                .chartForegroundStyleScale([
                    String(localized: "App"): LV.ember,
                    String(localized: "Health"): LV.ice,
                ])
                .chartYScale(domain: WeightLogic.yDomain(for: data))
                .chartXScale(domain: xDomain)
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 220)
                .padding(.vertical, 8)
            }
        }
    }

    private var buckets: [WeightBucket] {
        WeightLogic.buckets(visible: visible, granularity: range.granularity)
    }

    private var xDomain: ClosedRange<Date> {
        WeightLogic.xDomain(range: range, buckets: buckets)
    }

    private func refreshRows() async {
        let person = appState.activePersonId
        guard let fresh = try? await APIClient.shared.diary(person: person),
              person == appState.activePersonId else { return }
        rows = fresh
    }

    private func load(sync: Bool = false) async {
        let person = appState.activePersonId
        if loadedPerson != person {
            loadedPerson = person
            loaded = false
            rows = []
            loadError = nil
        }
        if rows.isEmpty, let cached: [DiaryRow] = DiskCache.read("diary", person: person) {
            rows = cached
        }
        do {
            let fresh = try await APIClient.shared.diary(person: person)
            guard person == appState.activePersonId else { return }
            rows = fresh
            loaded = true
            loadError = nil
        } catch {
            guard !Task.isCancelled, person == appState.activePersonId else { return }
            loaded = true
            loadError = error.localizedDescription
            return
        }
        // Pull to refresh also joins a sync that is already running.
        if sync || !health.busy { await syncHealth() }
    }

    private func connectHealth() async {
        // Asks for every synced type (weight, nutrition, steps, workouts) in one sheet.
        guard await healthSync.requestAccess() else { return }
        await syncHealth()
        Task { await HealthSync.shared.sync(reason: "connect") }
    }

    private func syncHealth() async {
        let person = appState.activePersonId
        guard healthSync.syncs(person: person) else { return }
        let synced = await health.synchronize(person: person, rows: rows)
        guard person == appState.activePersonId else { return }
        if health.outcome == .finished { rows = synced }
        guard health.progress?.phase == .done else { return }
        try? await Task.sleep(for: .seconds(2.5))
        if health.progress?.phase == .done {
            health.progress = nil
        }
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

    /// Returns the message for the sheet, which stays open until the save worked.
    private func save(date: Date, weight: Double, opened: DiaryRow?) async -> String? {
        guard Limits.bodyWeightKg.contains(weight) else { return Limits.bodyWeightKg.message }
        let day = DayString.string(from: date)
        let person = appState.activePersonId
        let plan = WeightLogic.savePlan(rows: rows, day: day, opened: opened)
        do {
            let saved = try await APIClient.shared.upsertDiaryWeight(
                date: day, weight: weight, id: plan.targetId, person: person
            )
            await health.write(saved, person: person)
            // Saving again after a failure here is safe: both steps give the same result.
            if plan.clearsOpenedRow, let opened {
                try await remove(opened, person: person, clearing: .app)
            }
        } catch {
            return error.localizedDescription
        }
        if opened == nil { Analytics.send("Weight.entryAdded") }
        await refreshRows()
        return nil
    }

    private func delete(_ row: DiaryRow, clearing: WeightClearing) async {
        do {
            try await remove(row, person: appState.activePersonId, clearing: clearing)
            await refreshRows()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ row: DiaryRow, person: String, clearing: WeightClearing) async throws {
        let day = String(row.date.prefix(10))
        if row.id > 0 {
            try await clearWeights(row, day: day, person: person, clearing: clearing)
        } else {
            // Not on the server yet: take the queued write back.
            await APIClient.shared.cancelQueuedDiaryWrite(date: day, person: person)
        }
        if clearing != .health {
            await health.delete(day: day, person: person)
        }
    }

    private func clearWeights(
        _ row: DiaryRow,
        day: String,
        person: String,
        clearing: WeightClearing
    ) async throws {
        let patch: DiaryWeightPatch
        switch clearing {
        case .app:
            patch = DiaryWeightPatch(
                id: row.id,
                date: day,
                weight: nil,
                source: .app,
                includeWeight: true,
                includeHealthWeight: false
            )
        case .health:
            patch = DiaryWeightPatch(
                id: row.id,
                date: day,
                healthWeight: nil,
                includeWeight: false,
                includeHealthWeight: true
            )
        case .both:
            patch = DiaryWeightPatch(
                id: row.id,
                date: day,
                weight: nil,
                source: .app,
                healthWeight: nil,
                includeWeight: true,
                includeHealthWeight: true
            )
        }
        _ = try await APIClient.shared.upsertDiaryPatch(patch, person: person)
    }
}

private enum WeightClearing {
    case app, health, both
}

private struct WeightEntryRow: View {
    let row: DiaryRow

    /// App and Health weights of the day differ and the user keeps both.
    private var hasConflict: Bool {
        WeightLogic.hasConflict(
            app: row.appWeight, health: row.importedWeight,
            showsConflicts: HealthPriority.showsConflicts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(DayString.label(String(row.date.prefix(10))))
                Spacer()
                if row.hasSyncConflict {
                    SyncConflictBadge()
                }
                if hasConflict {
                    HealthConflictIcon()
                }
            }
            HStack(spacing: 12) {
                if let kg = row.appWeight {
                    weightValue(kg, source: .app)
                }
                if let kg = row.importedWeight {
                    weightValue(kg, source: .health)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func weightValue(_ kg: Double, source: DiaryWeightSource) -> some View {
        HStack(spacing: 6) {
            WeightSourceBadge(source: source)
            Text(verbatim: "\(kg.short()) kg")
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(source == .app
            ? String(localized: "Added in PreWorkout")
            : String(localized: "Imported from Apple Health"))
        .accessibilityValue(Text(verbatim: "\(kg.short()) kg"))
    }
}

private struct WeightSourceBadge: View {
    let source: DiaryWeightSource

    private var color: Color { source == .app ? LV.ember : LV.ice }

    var body: some View {
        Text(source == .app ? String(localized: "App") : String(localized: "Health"))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

private struct WeightEditor: Identifiable {
    let id = UUID()
    var date: Date
    var weight: Double?
    /// The entry being edited, nil for a new one.
    var row: DiaryRow?
    var importedWeight: Double?

    init(row: DiaryRow?) {
        if let row, let date = DayString.date(from: String(row.date.prefix(10))) {
            self.date = date
            self.weight = row.appWeight ?? row.importedWeight
            self.row = row
            self.importedWeight = row.hasBothWeights ? row.importedWeight : nil
        } else {
            self.date = Date()
            self.weight = nil
            self.row = nil
            self.importedWeight = nil
        }
    }
}

private struct WeightEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var editor: WeightEditor
    /// Returns nil when saved, else the message to show.
    var onSave: (Date, Double, DiaryRow?) async -> String?
    @State private var saving = false
    @State private var error: String?

    private var canSave: Bool {
        guard let weight = editor.weight else { return false }
        return Limits.bodyWeightKg.contains(weight)
    }

    var body: some View {
        NavigationStack {
            Form {
                if WeightLogic.allowsDateChange(opened: editor.row) {
                    DatePicker("Date", selection: $editor.date, in: ...Date(), displayedComponents: .date)
                } else {
                    LabeledContent("Date") {
                        Text(verbatim: DayString.label(DayString.string(from: editor.date)))
                    }
                    Text("This weight comes from Apple Health, so its date can't be changed here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                DecimalField("weight.bodyWeight", value: $editor.weight, unit: "kg", limit: Limits.bodyWeightKg)
                if let imported = editor.importedWeight {
                    LabeledContent("Health") {
                        Text(verbatim: "\(imported.short()) kg")
                            .monospacedDigit()
                    }
                    Text("Imported from Apple Health")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error {
                    ErrorText(message: error)
                }
            }
            .navigationTitle(editor.row == nil ? String(localized: "Add weight") : String(localized: "Edit weight"))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(
                title: "Save",
                message: canSave ? nil : Limits.bodyWeightKg.message,
                isEnabled: canSave,
                isSaving: saving
            ) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .appSheet([.medium])
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard let weight = editor.weight, Limits.bodyWeightKg.contains(weight), !saving else { return }
        saving = true
        error = nil
        Task {
            if let message = await onSave(editor.date, weight, editor.row) {
                error = message
                saving = false
            } else {
                dismiss()
            }
        }
    }
}
