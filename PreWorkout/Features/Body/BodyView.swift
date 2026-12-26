import SwiftUI

/// Tab: body weight, BMI and the calorie calculator / daily goal.
struct BodyView: View {
    @Environment(AppState.self) private var appState
    @State private var weight: (date: String, kg: Double)?
    @State private var heightCm: Double?
    @State private var goal: NutritionGoal?
    @State private var intake: (day: String, values: NutritionValues)?
    @State private var gate = ReloadGate()
    @State private var today = DayString.today
    @State private var healthDays: [HealthDay] = []
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var healthSync = HealthSync.shared
    @AppStorage(AppSettings.healthPriorityKey) private var priority: HealthPriority = .keepBoth

    var body: some View {
        NavigationStack {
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
                    NavigationLink {
                        WeightView()
                    } label: {
                        IconRow(
                            "weight.bodyWeight",
                            icon: "scalemass",
                            value: weight.map { "\($0.kg.short()) kg" } ?? String(localized: "Add")
                        )
                    }
                    if let bmi {
                        IconRow("BMI", icon: "ruler", value: bmi.short())
                    }
                } header: {
                    Text("Body")
                }

                if HealthSync.isAvailable {
                    Section {
                        NavigationLink {
                            StepsView()
                        } label: {
                            IconRow("Steps", icon: "figure.walk", value: stepsSummary)
                        }
                    } header: {
                        Text("Activity")
                    } footer: {
                        if !healthSync.isConnected {
                            Text("Connect the app to Apple Health in Settings to see your steps.")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        NutritionDaysView()
                    } label: {
                        HStack {
                            IconRow("Calories", icon: "flame", value: amount(intake?.values.kcal, goal?.kcal, "kcal"))
                            if hasNutritionConflict {
                                HealthConflictIcon()
                            }
                        }
                    }
                    IconRow("Protein", icon: "p.circle", value: amount(intake?.values.protein, goal?.protein, "g"))
                    IconRow("Carbs", icon: "c.circle", value: amount(intake?.values.carbs, goal?.carbs, "g"))
                    IconRow("nutrition.fatSummary", icon: "f.circle", value: amount(intake?.values.fat, goal?.fat, "g"))
                    NavigationLink {
                        CalculatorView()
                    } label: {
                        IconRow("Calories & daily goal", icon: "target", value: goalSummary)
                    }
                } header: {
                    Text("Nutrition")
                } footer: {
                    if let intake {
                        if intake.day == today {
                            Text("Today's diary entries.")
                        } else {
                            Text("Data from \(DayString.label(intake.day))")
                        }
                    } else {
                        Text("No diary entries yet.")
                    }
                }
                }
            }
            .navigationTitle("Body")
            .screenRefresh(
                refresh: load, onOutboxFlushed: load, onHealthSync: load, reloadOnDayChange: true
            )
        }
        .appNavigationChrome()
        .keepsTabBarVisible("body")
    }

    /// Cached/fetched rows are shown as soon as any exists; the loading and
    /// error+retry states only replace the content when there is nothing.
    private var hasCachedData: Bool { weight != nil || goal != nil || intake != nil }
    private var showsInitialLoading: Bool { !hasLoaded && !hasCachedData }
    private var showsInitialError: Bool { hasLoaded && !hasCachedData && loadError != nil }

    /// "8 532 · śr. 7 900" (today and the 7-day average).
    private var stepsSummary: String {
        let stepsToday = healthDays.first { $0.date == today }?.steps ?? 0
        guard let start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) else { return "–" }
        let from = DayString.string(from: start)
        let week = healthDays.filter { $0.date >= from }.compactMap(\.steps).filter { $0 > 0 }
        guard stepsToday > 0 || !week.isEmpty else { return "–" }
        let mean = week.isEmpty ? 0 : week.reduce(0, +) / week.count
        return String(localized: "\(stepsToday.formatted()) · avg \(mean.formatted())")
    }

    /// Shown day differs between the diary and Health ("Keep both" priority only).
    private var hasNutritionConflict: Bool {
        guard priority == .keepBoth, let intake else { return false }
        guard let health = healthDays.first(where: { $0.date == intake.day })
            .flatMap(NutritionValues.init(day:)) else { return false }
        return !intake.values.matches(health)
    }

    private var goalSummary: String {
        guard let goal, goal.kcal != nil || goal.protein != nil || goal.fat != nil || goal.carbs != nil else {
            return String(localized: "No goal")
        }
        // The macros have their own rows above; all four don't fit beside the title.
        if let kcal = goal.kcal { return "\(kcal.short(0)) kcal" }
        return GoalFormat.summary(goal.kcal, goal.protein, goal.fat, goal.carbs)
    }

    /// "1800 / 2200 kcal" (goal shown when set), "–" when nothing is logged.
    private func amount(_ value: Double?, _ target: Double?, _ unit: String) -> String {
        guard let value else { return "–" }
        if let target { return "\(value.short(0)) / \(target.short(0)) \(unit)" }
        return "\(value.short(0)) \(unit)"
    }

    private var bmi: Double? {
        guard let weight, let cm = heightCm, cm > 0 else { return nil }
        let m = cm / 100
        return weight.kg / (m * m)
    }

    private func load() async {
        await gate.run { await performLoad() }
    }

    private func performLoad() async {
        today = DayString.today
        let person = appState.activePersonId
        if weight == nil, let rows: [DiaryRow] = DiskCache.read("diary", person: person) {
            weight = rows.filter(\.hasAnyWeight)
                .max { $0.date < $1.date }
                .map { (String($0.date.prefix(10)), $0.displayWeight ?? 0) }
        }
        if intake == nil, let rows: [DiaryRow] = DiskCache.read("diary", person: person) {
            intake = TodayLogic.intake(diary: rows, today: today)
        }
        if heightCm == nil, let cached: UserSettings = DiskCache.read("settings", person: person) {
            heightCm = Double(cached.height.replacingOccurrences(of: ",", with: "."))
        }
        if goal == nil, let cached: NutritionGoal = DiskCache.read("goals", person: person) {
            goal = cached
        }
        // On failure keep whatever is cached/on screen: a failed fetch must
        // never clear the goal (or weight/intake) to nil — only a successful
        // response may replace it, including a successful "no goal" reply.
        var failure: String?
        do {
            let settings = try await APIClient.shared.settings(person: person)
            heightCm = Double(settings.height.replacingOccurrences(of: ",", with: "."))
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        do {
            goal = try await APIClient.shared.goal(person: person)
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        do {
            weight = try await APIClient.shared.latestWeight(person: person)
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        do {
            let rows = try await APIClient.shared.diary(person: person)
            intake = TodayLogic.intake(diary: rows, today: today)
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        if let healthFailure = await loadHealth(person: person), failure == nil {
            failure = healthFailure
        }
        loadError = failure
        hasLoaded = true
    }

    private func loadHealth(person: String) async -> String? {
        guard HealthSync.isAvailable, HealthSync.syncPersonId() == person else {
            healthDays = []
            return nil
        }
        if healthDays.isEmpty, let cached: [HealthDay] = DiskCache.read("health-days", person: person) {
            healthDays = cached
        }
        guard let start = Calendar.current.date(byAdding: .day, value: -60, to: Date()) else { return nil }
        do {
            healthDays = try await APIClient.shared.healthDays(
                person: person,
                from: DayString.string(from: start),
                to: DayString.today
            )
            return nil
        } catch {
            // Keep the cached/current days on failure.
            return error.localizedDescription
        }
    }
}
