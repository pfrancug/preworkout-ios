import SwiftUI

/// Tab: body weight, BMI and the calorie calculator / daily goal.
struct BodyView: View {
    @Environment(AppState.self) private var appState
    @State private var weight: (date: String, kg: Double)?
    @State private var heightCm: Double?
    @State private var goal: NutritionGoal?
    @State private var intake: DiaryRow?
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
                            "Waga",
                            icon: "scalemass",
                            value: weight.map { "\($0.kg.short()) kg" } ?? String(localized: "Dodaj")
                        )
                    }
                    if let bmi {
                        IconRow("BMI", icon: "ruler", value: bmi.short())
                    }
                } header: {
                    Text("Ciało")
                }

                if HealthSync.isAvailable {
                    Section {
                        NavigationLink {
                            StepsView()
                        } label: {
                            IconRow("Kroki", icon: "figure.walk", value: stepsSummary)
                        }
                    } header: {
                        Text("Aktywność")
                    } footer: {
                        if !healthSync.isConnected {
                            Text("Połącz aplikację z Apple Health w ustawieniach, żeby widzieć kroki.")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        NutritionDaysView()
                    } label: {
                        HStack {
                            IconRow("Kalorie", icon: "flame", value: amount(intake?.kcal, goal?.kcal, "kcal"))
                            if hasNutritionConflict {
                                HealthConflictIcon()
                            }
                        }
                    }
                    IconRow("Białko", icon: "p.circle", value: amount(intake?.protein, goal?.protein, "g"))
                    IconRow("Węglowodany", icon: "c.circle", value: amount(intake?.carbs, goal?.carbs, "g"))
                    IconRow("Tłuszcze", icon: "f.circle", value: amount(intake?.fat, goal?.fat, "g"))
                    NavigationLink {
                        CalculatorView()
                    } label: {
                        IconRow("Kalorie i cel dzienny", icon: "target", value: goalSummary)
                    }
                } header: {
                    Text("Odżywianie")
                } footer: {
                    if let intake {
                        let day = String(intake.date.prefix(10))
                        if day == DayString.today {
                            Text("Dzisiejsze wpisy z dziennika.")
                        } else {
                            Text("Dane z \(DayString.label(day))")
                        }
                    } else {
                        Text("Brak wpisów w dzienniku.")
                    }
                }
                }
            }
            .navigationTitle("Ciało")
            .onAppear { Task { await load() } }
            .refreshable { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .outboxFlushed)) { _ in Task { await load() } }
            .onReceive(NotificationCenter.default.publisher(for: .healthSyncDidUpdate)) { _ in Task { await load() } }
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
        let today = healthDays.first { $0.date == DayString.today }?.steps ?? 0
        guard let start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) else { return "–" }
        let from = DayString.string(from: start)
        let week = healthDays.filter { $0.date >= from }.compactMap(\.steps).filter { $0 > 0 }
        guard today > 0 || !week.isEmpty else { return "–" }
        let mean = week.isEmpty ? 0 : week.reduce(0, +) / week.count
        return String(localized: "\(today.formatted()) · śr. \(mean.formatted())")
    }

    /// Shown day differs between the diary and Health ("Keep both" priority only).
    private var hasNutritionConflict: Bool {
        guard priority == .keepBoth, let intake else { return false }
        let day = String(intake.date.prefix(10))
        guard let health = healthDays.first(where: { $0.date == day }).flatMap(NutritionValues.init(day:)),
              let app = NutritionValues.diary([intake]) else { return false }
        return !app.matches(health)
    }

    private var goalSummary: String {
        guard let goal, goal.kcal != nil || goal.protein != nil || goal.fat != nil || goal.carbs != nil else {
            return String(localized: "Brak celu")
        }
        return GoalFormat.summary(goal.kcal, goal.protein, goal.fat, goal.carbs)
    }

    /// "1800 / 2200 kcal" (goal shown when set), "–" when nothing is logged.
    private func amount(_ value: Double?, _ target: Double?, _ unit: String) -> String {
        guard let value else { return "–" }
        if let target { return "\(value.short(0)) / \(target.short(0)) \(unit)" }
        return "\(value.short(0)) \(unit)"
    }

    /// Today's diary row when it has intake, otherwise the latest row that does.
    private static func nutritionRow(_ rows: [DiaryRow]) -> DiaryRow? {
        let logged = rows.filter(\.hasNutrition)
        return logged.first { String($0.date.prefix(10)) == DayString.today }
            ?? logged.max { $0.date < $1.date }
    }

    private var bmi: Double? {
        guard let weight, let cm = heightCm, cm > 0 else { return nil }
        let m = cm / 100
        return weight.kg / (m * m)
    }

    private func load() async {
        let person = appState.activePersonId
        if weight == nil, let rows: [DiaryRow] = DiskCache.read("diary", person: person) {
            weight = rows.filter(\.hasAnyWeight)
                .max { $0.date < $1.date }
                .map { (String($0.date.prefix(10)), $0.displayWeight ?? 0) }
        }
        if intake == nil, let rows: [DiaryRow] = DiskCache.read("diary", person: person) {
            intake = Self.nutritionRow(rows)
        }
        if heightCm == nil, let cached: UserSettings = DiskCache.read("settings", person: person) {
            heightCm = Double(cached.height)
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
            heightCm = Double(settings.height)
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
            intake = Self.nutritionRow(rows)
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
