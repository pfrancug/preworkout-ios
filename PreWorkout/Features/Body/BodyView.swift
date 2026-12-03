import SwiftUI

/// Tab: body weight, BMI and the calorie calculator / daily goal.
struct BodyView: View {
    @Environment(AppState.self) private var appState
    @State private var weight: (date: String, kg: Double)?
    @State private var heightCm: Double?
    @State private var goal: NutritionGoal?
    @State private var intake: DiaryRow?

    var body: some View {
        NavigationStack {
            List {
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

                Section {
                    IconRow("Kalorie", icon: "flame", value: amount(intake?.kcal, goal?.kcal, "kcal"))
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
            .navigationTitle("Ciało")
            .onAppear { Task { await load() } }
            .refreshable { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .outboxFlushed)) { _ in Task { await load() } }
        }
        .appNavigationChrome()
        .keepsTabBarVisible("body")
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
        if let settings = try? await APIClient.shared.settings(person: person) {
            heightCm = Double(settings.height)
        }
        if let value = try? await APIClient.shared.goal(person: person) { goal = value } else { goal = nil }
        if let latest = try? await APIClient.shared.latestWeight(person: person) { weight = latest }
        if let rows = try? await APIClient.shared.diary(person: person) { intake = Self.nutritionRow(rows) }
    }
}
