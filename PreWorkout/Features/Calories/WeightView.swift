import Charts
import SwiftUI

/// Weight history: chart, add/edit, and two-way Apple Health sync.
struct WeightView: View {
    @Environment(AppState.self) private var appState
    @State private var rows: [DiaryRow] = []
    @State private var range: WeightRange = .months6
    @State private var editor: WeightEditor?
    @State private var pendingDelete: DiaryRow?
    @State private var error: String?
    @State private var health = HealthWeightSync.shared
    @State private var loaded = false
    @State private var visibleEntryCount = 10

    private var weighIns: [DiaryRow] {
        rows.filter(\.hasAnyWeight)
            .sorted { $0.date < $1.date }
    }

    private var visible: [DiaryRow] {
        guard let start = range.startDate else { return weighIns }
        let key = DayString.string(from: start)
        return weighIns.filter { $0.date >= key }
    }

    var body: some View {
        List {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(WeightRange.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                chart
            }

            if HealthWeightSync.isAvailable {
                Section {
                    if health.canShare {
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
                } footer: {
                    Text("Weight, calories, macros, steps and workouts sync with Apple Health both ways, automatically. Data from Apple Health is never shared with anyone and is not used for advertising.")
                }
            }

            Section {
                if weighIns.isEmpty {
                    Text("No weight entries yet")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(weighIns.reversed().prefix(visibleEntryCount))) { row in
                        Button {
                            editor = WeightEditor(row: row)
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
            WeightEditorSheet(editor: item) { date, weight, id in
                await save(date: date, weight: weight, id: id)
            }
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
        .task {
            if !loaded { await load() }
        }
        .screenRefresh(
            loadOnAppear: false,
            refresh: { await load() },
            pullToRefresh: { await load(sync: true) },
            onOutboxFlushed: { await load() },
            onHealthSync: refreshRows
        )
        .onChange(of: health.lastError) { _, newValue in
            error = newValue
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
                        Text(progressLabel(progress))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else if progress.total > 0 {
                    ProgressView(value: progress.fraction)
                    Text(progressLabel(progress))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(progressLabel(progress))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func progressLabel(_ progress: HealthSyncProgress) -> String {
        let done = progress.done
        let total = progress.total
        switch progress.phase {
        case .reading:
            return String(localized: "Reading from Health…")
        case .resuming:
            return String(localized: "Resumed sync…")
        case .importing:
            return String(localized: "Importing \(done)/\(total)")
        case .writing:
            return String(localized: "Saving to Health \(done)/\(total)")
        case .paused:
            if total > 0 {
                return String(localized: "Paused \(done)/\(total)")
            }
            return String(localized: "Paused. It will resume when you return to the app")
        case .done:
            return String(localized: "Synced")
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
            let showPoints = data.count < 2 || data.count <= 45
            let summary = chartSummary(data)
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
                        ForEach(plotPoints(data)) { point in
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
                .chartYScale(domain: yDomain(for: data))
                .chartXScale(domain: xDomain)
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 220)
                .padding(.vertical, 8)
            }
        }
    }

    /// Daily values for short ranges, weekly averages for ~6 months, monthly averages beyond.
    private var buckets: [WeightBucket] {
        let calendar = Calendar.current
        var groups: [Date: [DiaryRow]] = [:]
        for row in visible {
            guard let day = DayString.date(from: String(row.date.prefix(10))) else { continue }
            groups[range.granularity.bucketStart(for: day, calendar: calendar), default: []].append(row)
        }
        return groups.compactMap { start, rows -> WeightBucket? in
            let trends = rows.compactMap(\.displayWeight)
            guard !trends.isEmpty else { return nil }
            let all = rows.flatMap { [$0.appWeight, $0.importedWeight].compactMap { $0 } }
            let apps = rows.compactMap(\.appWeight)
            let healths = rows.compactMap(\.importedWeight)
            return WeightBucket(
                date: start,
                app: apps.isEmpty ? nil : apps.reduce(0, +) / Double(apps.count),
                health: healths.isEmpty ? nil : healths.reduce(0, +) / Double(healths.count),
                trend: trends.reduce(0, +) / Double(trends.count),
                low: all.min() ?? trends.min() ?? 0,
                high: all.max() ?? trends.max() ?? 0
            )
        }
        .sorted { $0.date < $1.date }
    }

    private func plotPoints(_ data: [WeightBucket]) -> [WeightChartPoint] {
        data.flatMap { bucket -> [WeightChartPoint] in
            var points: [WeightChartPoint] = []
            if let kg = bucket.app {
                points.append(WeightChartPoint(id: "\(bucket.date.timeIntervalSince1970)-app", date: bucket.date, kg: kg, source: .app))
            }
            if let kg = bucket.health {
                points.append(WeightChartPoint(id: "\(bucket.date.timeIntervalSince1970)-health", date: bucket.date, kg: kg, source: .health))
            }
            return points
        }
    }

    /// Fit the axis to the data (like Apple Health) instead of starting at zero.
    /// A single value still gets padding so the point is not glued to both edges.
    private func yDomain(for data: [WeightBucket]) -> ClosedRange<Double> {
        guard let low = data.map(\.low).min(), let high = data.map(\.high).max(),
              low.isFinite, high.isFinite, low <= high else { return 0...1 }
        let pad = max((high - low) * 0.1, 1)
        return floor(low - pad)...ceil(high + pad)
    }

    /// Keep the selected range on the X axis so one isolated point is not stretched
    /// to the full width (or clipped). Empty buckets are not inserted, so gaps
    /// stay empty and isolated points still plot.
    private var xDomain: ClosedRange<Date> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var start = range.startDate.map { calendar.startOfDay(for: $0) }
            ?? buckets.first.map { calendar.startOfDay(for: $0.date) }
            ?? today
        var end = today
        if let first = buckets.first?.date, first < start { start = first }
        if let last = buckets.last?.date, last > end { end = last }
        return min(start, end)...max(start, end)
    }

    private func chartSummary(_ data: [WeightBucket]) -> (label: String, kg: Double) {
        if range.granularity != .day, data.count >= 2 {
            let values = data.map(\.trend)
            return (String(localized: "weight.average"), values.reduce(0, +) / Double(values.count))
        }
        if let last = visible.last, let kg = last.displayWeight {
            return (String(localized: "weight.bodyWeight"), kg)
        }
        return (String(localized: "weight.bodyWeight"), data[data.count - 1].trend)
    }

    private func refreshRows() async {
        let person = appState.activePersonId
        do {
            rows = try await APIClient.shared.diary(person: person)
        } catch {
            guard !Task.isCancelled else { return }
        }
    }

    private func load(sync: Bool = false) async {
        let person = appState.activePersonId
        if rows.isEmpty, let cached: [DiaryRow] = DiskCache.read("diary", person: person) {
            rows = cached
        }
        do {
            rows = try await APIClient.shared.diary(person: person)
            loaded = true
            if health.busy { return }
            if sync, HealthWeightSync.isAvailable, health.canShare {
                await syncHealth()
            } else if !sync, health.canShare, loaded {
                await syncHealth()
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func connectHealth() async {
        // Asks for every synced type (weight, nutrition, steps, workouts) in one sheet.
        _ = await HealthSync.shared.requestAccess()
        await syncHealth()
        Task { await HealthSync.shared.sync(reason: "connect") }
    }

    private func syncHealth() async {
        let person = appState.activePersonId
        rows = await health.synchronize(person: person, rows: rows)
        guard health.progress?.phase == .done else { return }
        try? await Task.sleep(for: .seconds(2.5))
        if health.progress?.phase == .done {
            health.progress = nil
        }
    }

    private func save(date: Date, weight: Double, id: Int?) async {
        guard Limits.bodyWeightKg.contains(weight) else {
            error = Limits.bodyWeightKg.message
            return
        }
        let day = DayString.string(from: date)
        let person = appState.activePersonId
        do {
            let saved = try await APIClient.shared.upsertDiaryWeight(date: day, weight: weight, id: id, person: person)
            if id == nil {
                Analytics.send("Weight.entryAdded")
            }
            rows = try await APIClient.shared.diary(person: person)
            await health.write(saved, person: person)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ row: DiaryRow, clearing: WeightClearing) async {
        let person = appState.activePersonId
        let day = String(row.date.prefix(10))
        do {
            if row.id > 0 {
                try await clearWeights(row, day: day, person: person, clearing: clearing)
                rows = try await APIClient.shared.diary(person: person)
            } else {
                rows.removeAll { $0.id == row.id && $0.date == row.date }
            }
            if clearing != .health {
                await health.delete(day: day, person: person)
            }
        } catch {
            self.error = error.localizedDescription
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

private struct WeightChartPoint: Identifiable {
    var id: String
    var date: Date
    var kg: Double
    var source: DiaryWeightSource

    var sourceTitle: String {
        switch source {
        case .app: String(localized: "App")
        case .health: String(localized: "Health")
        }
    }
}

private struct WeightEntryRow: View {
    let row: DiaryRow

    /// App and Health weights of the day differ and the user keeps both.
    private var hasConflict: Bool {
        guard HealthPriority.showsConflicts, let app = row.appWeight, let health = row.importedWeight else { return false }
        return abs(app - health) >= 0.05
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(DayString.label(String(row.date.prefix(10))))
                Spacer()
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

private enum WeightGranularity {
    case day, week, month

    func bucketStart(for day: Date, calendar: Calendar) -> Date {
        switch self {
        case .day:
            return calendar.startOfDay(for: day)
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
        case .month:
            return calendar.dateInterval(of: .month, for: day)?.start ?? calendar.startOfDay(for: day)
        }
    }
}

private struct WeightBucket: Identifiable {
    var id: Date { date }
    var date: Date
    var app: Double?
    var health: Double?
    /// Average of the preferred value (app, otherwise Health).
    var trend: Double
    var low: Double
    var high: Double
}

private enum WeightRange: String, CaseIterable, Identifiable {
    case week, month, months6, year, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: String(localized: "weight.rangeWeek")
        case .month: String(localized: "weight.rangeMonth")
        case .months6: String(localized: "6M")
        case .year: String(localized: "Year")
        case .all: String(localized: "All")
        }
    }

    var granularity: WeightGranularity {
        switch self {
        case .week, .month: .day
        case .months6: .week
        case .year, .all: .month
        }
    }

    var startDate: Date? {
        let calendar = Calendar.current
        switch self {
        case .week: return calendar.date(byAdding: .day, value: -7, to: Date())
        case .month: return calendar.date(byAdding: .month, value: -1, to: Date())
        case .months6: return calendar.date(byAdding: .month, value: -6, to: Date())
        case .year: return calendar.date(byAdding: .year, value: -1, to: Date())
        case .all: return nil
        }
    }
}

private struct WeightEditor: Identifiable {
    let id = UUID()
    var date: Date
    var weight: Double?
    var entryId: Int?
    var importedWeight: Double?

    init(row: DiaryRow?) {
        if let row, let date = DayString.date(from: String(row.date.prefix(10))) {
            self.date = date
            self.weight = row.appWeight ?? row.importedWeight
            self.entryId = row.id > 0 ? row.id : nil
            self.importedWeight = row.hasBothWeights ? row.importedWeight : nil
        } else {
            self.date = Date()
            self.weight = nil
            self.entryId = nil
            self.importedWeight = nil
        }
    }
}

private struct WeightEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var editor: WeightEditor
    var onSave: (Date, Double, Int?) async -> Void
    @State private var saving = false

    private var canSave: Bool {
        guard let weight = editor.weight else { return false }
        return Limits.bodyWeightKg.contains(weight)
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Date", selection: $editor.date, in: ...Date(), displayedComponents: .date)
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
            }
            .navigationTitle(editor.entryId == nil ? String(localized: "Add weight") : String(localized: "Edit weight"))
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
    }

    private func save() {
        guard let weight = editor.weight, Limits.bodyWeightKg.contains(weight), !saving else { return }
        saving = true
        Task {
            await onSave(editor.date, weight, editor.entryId)
            saving = false
            dismiss()
        }
    }
}
