import SwiftUI

/// Daily kcal and macros: the PreWorkout diary next to what other apps logged in
/// Apple Health. With the "Keep both" priority a day with different values gets
/// a conflict icon.
struct NutritionDaysView: View {
    @Environment(AppState.self) private var appState
    @State private var rows: [DiaryRow] = []
    @State private var healthDays: [HealthDay] = []
    @State private var loaded = false
    @State private var loadError: String?
    @AppStorage(AppSettings.healthPriorityKey) private var priority: HealthPriority = .keepBoth

    private static let days = 60

    private struct DayItem: Identifiable {
        let date: String
        let app: NutritionValues?
        let health: NutritionValues?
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
                    Text("Brak wpisów w dzienniku.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        row(item)
                    }
                }
            } footer: {
                Text("PreWorkout to wartości z dziennika, Health to wpisy innych aplikacji z Apple Health. Przy pierwszeństwie „Zachowaj oba” dzień z różnymi wartościami ma ikonę konfliktu.")
            }
            }
        }
        .navigationTitle("Odżywianie")
        .navigationBarTitleDisplayMode(.inline)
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
                let app = byDay[day].flatMap(NutritionValues.diary)
                let fromHealth = health[day]
                guard app != nil || fromHealth != nil else { return nil }
                return DayItem(date: day, app: app, health: fromHealth)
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
}

/// Orange warning shown on a day where PreWorkout and Health disagree.
struct HealthConflictIcon: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityLabel(Text("Konflikt z Apple Health"))
    }
}

enum NutritionText {
    /// "2100 kcal · B 150 · W 200 · T 70"
    static func summary(_ values: NutritionValues) -> String {
        var parts: [String] = []
        if let kcal = values.kcal { parts.append("\(kcal.short(0)) kcal") }
        if let protein = values.protein { parts.append(String(localized: "B \(protein.short(0))")) }
        if let carbs = values.carbs { parts.append(String(localized: "W \(carbs.short(0))")) }
        if let fat = values.fat { parts.append(String(localized: "T \(fat.short(0))")) }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }
}
