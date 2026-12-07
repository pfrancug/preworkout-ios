import Charts
import SwiftUI

/// First tab: how the day is going. Nutrition against the goal, steps, weight
/// trend, last workout and a heatmap of recent weeks, with the start button
/// pinned at the bottom.
struct TodayView: View {
    @Environment(AppState.self) private var appState
    @Environment(LiveStore.self) private var live
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Starts an empty live workout and opens it.
    let onStart: () -> Void
    /// Opens the running live workout.
    let onResume: () -> Void
    let onOpenCalendar: () -> Void

    @State private var diary: [DiaryRow] = []
    @State private var goal: NutritionGoal?
    @State private var workouts: [WorkoutSummary] = []
    @State private var healthWorkouts: [HealthWorkout] = []
    @State private var steps: [HealthStepsHour] = []
    @State private var healthSync = HealthSync.shared
    @State private var loading = false
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var showStartOptions = false

    private static let heatmapWeeks = 12
    private static let stepsDays = 35

    var body: some View {
        NavigationStack {
            ZStack {
                LiveAmbient(mood: .active)
                ScrollView {
                    VStack(spacing: 14) {
                        Text(verbatim: DayString.dayLong(DayString.today))
                            .font(.system(size: 15))
                            .foregroundStyle(LV.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if showsInitialLoading {
                            ProgressView().frame(maxWidth: .infinity)
                                .padding(.top, 40)
                        } else if showsInitialError {
                            if let loadError {
                                LoadErrorBanner(message: loadError, retry: load)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 24)
                            }
                        } else {
                        if let loadError {
                            LoadErrorBanner(message: loadError, retry: load)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        nutritionCard
                        if healthOn {
                            stepsCard
                        }
                        weightCard
                        lastWorkoutCard
                        heatmapCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .foregroundStyle(LV.text)
            .navigationTitle("Dziś")
            .safeAreaInset(edge: .bottom, spacing: 0) { startBar }
            .onAppear { Task { await load() } }
            .refreshable {
                if healthOn { await healthSync.sync(reason: "today") }
                await load()
            }
            .onReceive(NotificationCenter.default.publisher(for: .outboxFlushed)) { _ in Task { await load() } }
            .onReceive(NotificationCenter.default.publisher(for: .healthSyncDidUpdate)) { _ in Task { await load() } }
            .sheet(isPresented: $showStartOptions) {
                StartOptionsSheet(onStarted: onStart)
            }
        }
        .preferredColorScheme(.dark)
        .appNavigationChrome()
        .toolbarBackground(LV.bg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
        .keepsTabBarVisible("today")
    }

    /// Cached/fetched data is shown as soon as any exists; loading and
    /// error+retry only replace the cards when there is nothing cached.
    private var hasCachedData: Bool {
        !diary.isEmpty || goal != nil || !workouts.isEmpty || !steps.isEmpty || !healthWorkouts.isEmpty
    }
    private var showsInitialLoading: Bool { !hasLoaded && !hasCachedData }
    private var showsInitialError: Bool { hasLoaded && !hasCachedData && loadError != nil }

    // MARK: Cards

    private func card<Content: View>(
        _ title: LocalizedStringKey,
        chevron: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).lvCaps()
                Spacer()
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LV.faint)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func mutedText(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.system(size: 15))
            .foregroundStyle(LV.muted)
    }

    // MARK: Nutrition

    private var todayNutrition: NutritionValues? {
        let rows = diary.filter { String($0.date.prefix(10)) == DayString.today && $0.hasNutrition }
        return NutritionValues.diary(rows)
    }

    private var nutritionCard: some View {
        NavigationLink {
            NutritionDaysView()
        } label: {
            card("Odżywianie") {
                if let values = todayNutrition, !values.isEmpty {
                    HStack(spacing: 18) {
                        kcalRing(values.kcal ?? 0, goal: goal?.kcal)
                        VStack(spacing: 10) {
                            macroBar("Białko", values.protein, goal?.protein, LV.ice)
                            macroBar("Węglowodany", values.carbs, goal?.carbs, LV.gold)
                            macroBar("Tłuszcze", values.fat, goal?.fat, LV.violet)
                        }
                    }
                } else {
                    mutedText("Dziś nic nie wpisano w dzienniku.")
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func fraction(_ value: Double, _ target: Double?) -> Double {
        guard let target, target > 0 else { return 0 }
        return min(max(value / target, 0), 1)
    }

    private func kcalRing(_ value: Double, goal target: Double?) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 10)
            Circle()
                .trim(from: 0, to: fraction(value, target))
                .stroke(LV.heroGradient, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(verbatim: value.short(0))
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(verbatim: target.map { "/ \($0.short(0)) kcal" } ?? "kcal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LV.muted)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: 104, height: 104)
        .animation(reduceMotion ? nil : LV.spring, value: value)
    }

    private func macroBar(_ title: LocalizedStringKey, _ value: Double?, _ target: Double?, _ color: Color) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LV.muted)
                Spacer()
                Text(verbatim: target.map { "\((value ?? 0).short(0)) / \($0.short(0)) g" } ?? "\((value ?? 0).short(0)) g")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(color)
                        .frame(width: max(proxy.size.width * fraction(value ?? 0, target), (value ?? 0) > 0 ? 4 : 0))
                }
            }
            .frame(height: 6)
        }
    }

    // MARK: Steps

    private var healthOn: Bool {
        HealthSync.isAvailable && HealthSync.syncPersonId() == appState.activePersonId
    }

    private var stepsByHour: [Int: Int] {
        Dictionary(steps.filter { $0.date == DayString.today }.map { ($0.hour, $0.steps) }, uniquingKeysWith: +)
    }

    private var stepsToday: Int { stepsByHour.values.reduce(0, +) }

    /// Mean of the last 7 days that have steps, today included.
    private var stepsAverage: Int {
        guard let start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) else { return 0 }
        let from = DayString.string(from: start)
        var totals: [String: Int] = [:]
        for hour in steps where hour.date >= from { totals[hour.date, default: 0] += hour.steps }
        let values = totals.values.filter { $0 > 0 }
        return values.isEmpty ? 0 : values.reduce(0, +) / values.count
    }

    @ViewBuilder private var stepsCard: some View {
        if healthSync.isConnected {
            NavigationLink {
                StepsView()
            } label: {
                card("Kroki") {
                    if stepsToday > 0 || stepsAverage > 0 {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: stepsToday.formatted())
                                .font(.system(size: 30, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                            Spacer()
                            if stepsAverage > 0 {
                                Text("śr. \(stepsAverage.formatted()) / dzień")
                                    .font(.system(size: 13))
                                    .foregroundStyle(LV.muted)
                            }
                        }
                        stepsChart
                    } else {
                        mutedText("Brak danych o krokach")
                    }
                }
            }
            .buttonStyle(LVPress(scale: 0.98))
        } else {
            card("Kroki", chevron: false) {
                mutedText("Połącz aplikację z Apple Health w ustawieniach, żeby widzieć kroki.")
                Button {
                    Task {
                        _ = await HealthSync.shared.requestAccess()
                        await HealthSync.shared.sync(reason: "connect")
                    }
                } label: {
                    Label("Połącz z Apple Health", systemImage: "heart")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .tint(LV.ember)
            }
        }
    }

    private var stepsChart: some View {
        let byHour = stepsByHour
        return Chart {
            ForEach(0..<24, id: \.self) { hour in
                BarMark(
                    x: .value(String(localized: "Czas"), Double(hour)),
                    y: .value(String(localized: "Kroki"), byHour[hour] ?? 0)
                )
                .foregroundStyle(LV.ember.gradient)
                .cornerRadius(2)
            }
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { value in
                AxisValueLabel {
                    if let hour = value.as(Double.self) {
                        Text(verbatim: String(format: "%02d", Int(hour)))
                            .font(.system(size: 10))
                            .foregroundStyle(LV.faint)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 70)
    }

    // MARK: Weight

    private struct WeightPoint: Identifiable {
        let day: String
        let date: Date
        let kg: Double
        var id: String { day }
    }

    private var weightPoints: [WeightPoint] {
        diary.compactMap { row -> WeightPoint? in
            guard let kg = row.displayWeight, kg > 0, row.hasAnyWeight else { return nil }
            let day = String(row.date.prefix(10))
            guard let date = DayString.date(from: day) else { return nil }
            return WeightPoint(day: day, date: date, kg: kg)
        }
        .sorted { $0.day < $1.day }
    }

    private var weightCard: some View {
        let all = weightPoints
        let windowStart = Calendar.current.date(byAdding: .day, value: -6, to: Date()).map(DayString.string(from:)) ?? ""
        let recent = all.filter { $0.day >= windowStart }
        return NavigationLink {
            WeightView()
        } label: {
            card("Waga") {
                if let latest = all.last {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "\(latest.kg.short()) kg")
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                        Spacer()
                        if recent.count >= 2, let first = recent.first {
                            weightChange(latest.kg - first.kg)
                        } else if latest.day < windowStart {
                            Text(verbatim: DayString.label(latest.day))
                                .font(.system(size: 13))
                                .foregroundStyle(LV.muted)
                        }
                    }
                    if recent.count >= 2 {
                        weightChart(recent)
                    }
                } else {
                    mutedText("Brak pomiarów wagi")
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func weightChange(_ delta: Double) -> some View {
        let rounded = (delta * 10).rounded() / 10
        let icon = rounded > 0 ? "arrow.up.right" : (rounded < 0 ? "arrow.down.right" : "arrow.right")
        let sign = rounded > 0 ? "+" : ""
        return HStack(spacing: 4) {
            Image(systemName: icon)
            Text(verbatim: "\(sign)\(rounded.short()) kg")
                .monospacedDigit()
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(LV.muted)
    }

    private func weightChart(_ points: [WeightPoint]) -> some View {
        Chart(points) { point in
            LineMark(
                x: .value(String(localized: "Data"), point.date, unit: .day),
                y: .value(String(localized: "Waga"), point.kg)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(LV.ice)
            PointMark(
                x: .value(String(localized: "Data"), point.date, unit: .day),
                y: .value(String(localized: "Waga"), point.kg)
            )
            .symbolSize(24)
            .foregroundStyle(LV.ice)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 56)
    }

    // MARK: Last workout

    private var lastWorkout: WorkoutSummary? {
        workouts.max { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// A Health workout newer than the last PreWorkout one (PreWorkout stays primary).
    private var newerHealthWorkout: HealthWorkout? {
        guard let latest = healthWorkouts.max(by: { ($0.date, $0.start) < ($1.date, $1.start) }) else { return nil }
        guard let last = lastWorkout else { return latest }
        return latest.date > String(last.date.prefix(10)) ? latest : nil
    }

    @ViewBuilder private var lastWorkoutCard: some View {
        if let workout = lastWorkout {
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink {
                    WorkoutDetailView(workoutId: workout.id)
                } label: {
                    card("Ostatni trening") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: workoutTitle(workout))
                                    .font(.system(size: 19, weight: .bold))
                                    .lineLimit(1)
                                Spacer()
                                Text(verbatim: DayString.label(String(workout.date.prefix(10))))
                                    .font(.system(size: 13))
                                    .foregroundStyle(LV.muted)
                            }
                            HStack(spacing: 14) {
                                if let minutes = workout.durationMin {
                                    Label("\(minutes) min", systemImage: "clock")
                                }
                                if workout.exerciseCount > 0 {
                                    Label("\(workout.exerciseCount) ćw.", systemImage: "figure.strengthtraining.traditional")
                                }
                                if workout.setCount > 0 {
                                    Label("\(workout.setCount) serii", systemImage: "number")
                                }
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(LV.muted)
                            .labelStyle(.titleAndIcon)
                            if !workout.exerciseNames.isEmpty {
                                Text(verbatim: workout.exerciseNames.joined(separator: ", "))
                                    .font(.system(size: 13))
                                    .foregroundStyle(LV.faint)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
                .buttonStyle(LVPress(scale: 0.98))

                if let health = newerHealthWorkout {
                    healthWorkoutRow(health)
                }
            }
        } else if let health = newerHealthWorkout {
            healthWorkoutRow(health)
        } else {
            card("Ostatni trening", chevron: false) {
                mutedText("Nie masz jeszcze treningów. Zacznij pierwszy poniżej.")
            }
        }
    }

    private func healthWorkoutRow(_ workout: HealthWorkout) -> some View {
        NavigationLink {
            HealthWorkoutDetailView(workout: workout)
        } label: {
            card("Ostatnia aktywność z Health") {
                HStack(spacing: 12) {
                    Image(systemName: workout.symbol)
                        .font(.system(size: 20))
                        .foregroundStyle(LV.ice)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: workout.title)
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                        Text(verbatim: "\(DayString.label(workout.date)) · \(durationText(seconds: workout.durationSec))")
                            .font(.system(size: 13))
                            .foregroundStyle(LV.muted)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func workoutTitle(_ workout: WorkoutSummary) -> String {
        if !workout.title.isEmpty { return workout.title }
        return workout.planDayName ?? String(localized: "Trening")
    }

    // MARK: Heatmap

    private static let mondayCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()

    private var workoutDays: [String: Int] {
        var days: [String: Int] = [:]
        for workout in workouts { days[String(workout.date.prefix(10)), default: 0] += 1 }
        return days
    }

    private var healthDays: [String: Int] {
        var days: [String: Int] = [:]
        for workout in healthWorkouts { days[workout.date, default: 0] += 1 }
        return days
    }

    private var heatmapCard: some View {
        let calendar = Self.mondayCalendar
        let now = Date()
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let start = calendar.date(byAdding: .weekOfYear, value: -(Self.heatmapWeeks - 1), to: thisWeek) ?? now
        let mine = workoutDays
        let health = healthDays
        let todayKey = DayString.today
        let thisWeekKey = DayString.string(from: thisWeek)
        let inWeek = Set(mine.keys).union(health.keys).filter { $0 >= thisWeekKey && $0 <= todayKey }.count
        return Button(action: onOpenCalendar) {
            card("Ostatnie 12 tygodni") {
                HStack(spacing: 4) {
                    ForEach(0..<Self.heatmapWeeks, id: \.self) { week in
                        VStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { day in
                                cell(
                                    calendar.date(byAdding: .day, value: week * 7 + day, to: start),
                                    todayKey: todayKey, mine: mine, health: health
                                )
                            }
                        }
                    }
                }
                HStack {
                    Text("Dni z treningiem w tym tygodniu")
                        .font(.system(size: 13))
                        .foregroundStyle(LV.muted)
                    Spacer()
                    Text(verbatim: "\(inWeek)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                if !health.isEmpty {
                    HStack(spacing: 14) {
                        legend("PreWorkout", LV.ember)
                        legend("Health", LV.ice)
                    }
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func legend(_ title: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color.opacity(0.8))
                .frame(width: 9, height: 9)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(LV.muted)
        }
    }

    private func cell(_ date: Date?, todayKey: String, mine: [String: Int], health: [String: Int]) -> some View {
        let key = date.map { DayString.string(from: $0) } ?? ""
        let future = key > todayKey
        let count = mine[key] ?? 0
        let fill: Color
        if future {
            fill = .clear
        } else if count > 0 {
            fill = LV.ember.opacity(count == 1 ? 0.6 : 1)
        } else if (health[key] ?? 0) > 0 {
            fill = LV.ice.opacity(0.55)
        } else {
            fill = Color.white.opacity(0.07)
        }
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(key == todayKey ? Color.white : Color.clear, lineWidth: 1.5)
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
    }

    // MARK: Start button

    private var startBar: some View {
        VStack(spacing: 6) {
            Button {
                live.tap()
                if live.session != nil { onResume() } else { onStart() }
            } label: {
                HStack(spacing: 10) {
                    if live.session != nil {
                        Image(systemName: "record.circle.fill")
                        Text("Wróć do treningu")
                    } else {
                        Image(systemName: "play.fill")
                        Text("Zacznij trening")
                    }
                }
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(
                    LinearGradient(colors: [LV.ember, LV.flame], startPoint: .leading, endPoint: .trailing),
                    in: Capsule()
                )
                .shadow(color: LV.ember.opacity(0.35), radius: 16, y: 6)
            }
            .buttonStyle(LVPress(scale: 0.97))
            if live.session == nil {
                Button {
                    live.tap()
                    showStartOptions = true
                } label: {
                    Text("Powtórz trening")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LV.muted)
                        .frame(height: 44)
                }
                .buttonStyle(LVPress(scale: 0.97))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(
            LinearGradient(colors: [LV.bg.opacity(0), LV.bg.opacity(0.92), LV.bg], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: Data

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let person = appState.activePersonId
        let health = HealthSync.isAvailable && HealthSync.syncPersonId() == person
        if diary.isEmpty, let cached: [DiaryRow] = DiskCache.read("diary", person: person) { diary = cached }
        if goal == nil, let cached: NutritionGoal = DiskCache.read("goals", person: person) { goal = cached }
        if workouts.isEmpty, let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) { workouts = cached }
        if health {
            if steps.isEmpty, let cached: [HealthStepsHour] = DiskCache.read("health-steps", person: person) { steps = cached }
            if healthWorkouts.isEmpty, let cached: [HealthWorkout] = DiskCache.read("health-workouts", person: person) {
                healthWorkouts = cached
            }
        } else {
            steps = []
            healthWorkouts = []
        }

        async let diaryResult = APIClient.shared.diary(person: person)
        async let goalResult = APIClient.shared.goal(person: person)
        async let workoutsResult = APIClient.shared.workouts(person: person)
        // On failure keep the cached/current values untouched; only a
        // successful response replaces them.
        var failure: String?
        do {
            diary = try await diaryResult
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        do {
            goal = try await goalResult
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }
        do {
            workouts = try await workoutsResult
        } catch {
            if failure == nil { failure = error.localizedDescription }
        }

        if health {
            let from = Calendar.current.date(byAdding: .day, value: -Self.stepsDays, to: Date()).map(DayString.string(from:)) ?? DayString.today
            do {
                steps = try await APIClient.shared.healthSteps(person: person, from: from, to: DayString.today)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
            do {
                healthWorkouts = try await APIClient.shared.healthWorkouts(person: person)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        loadError = failure
        hasLoaded = true
    }
}

/// The old start screen (orb, rest length, repeat a previous workout) in a sheet.
private struct StartOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LiveStore.self) private var live
    let onStarted: () -> Void

    var body: some View {
        NavigationStack {
            LiveStartView()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Zamknij") { dismiss() }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .onChange(of: live.session != nil) { _, started in
            guard started else { return }
            dismiss()
            onStarted()
        }
    }
}
