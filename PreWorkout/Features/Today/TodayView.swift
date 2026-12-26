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
    /// Derived from `diary` in `show(_:)`, not on every redraw.
    @State private var weightPoints: [TodayLogic.WeightPoint] = []
    @State private var goal: NutritionGoal?
    @State private var workouts: [WorkoutSummary] = []
    @State private var healthWorkouts: [HealthWorkout] = []
    @State private var steps: [HealthStepsHour] = []
    @State private var healthSync = HealthSync.shared
    @State private var gate = ReloadGate()
    /// State so the screen redraws when the day changes.
    @State private var today = DayString.today
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var showStartOptions = false
    /// A workout was started in the sheet; open it once the sheet is gone.
    @State private var startedInSheet = false
    @ScaledMetric(relativeTo: .title) private var bigStatSize: CGFloat = 30

    var body: some View {
        NavigationStack {
            ZStack {
                LiveAmbient(mood: .active)
                ScrollView {
                    VStack(spacing: 14) {
                        Text(verbatim: DayString.dayLong(today))
                            .font(.system(.subheadline))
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
            .navigationTitle("Today")
            .safeAreaInset(edge: .bottom, spacing: 0) { startBar }
            .screenRefresh(
                refresh: load,
                pullToRefresh: {
                    if healthOn { await healthSync.sync(reason: "today") }
                    await load()
                },
                onOutboxFlushed: load,
                onHealthSync: load,
                reloadOnDayChange: true
            )
            // Switching to the workout removes this screen, so wait until the
            // sheet has finished closing.
            .sheet(isPresented: $showStartOptions, onDismiss: {
                guard startedInSheet else { return }
                startedInSheet = false
                onStart()
            }) {
                StartOptionsSheet(onStarted: { startedInSheet = true })
            }
        }
        .preferredColorScheme(.dark)
        .appNavigationChrome()
        .keepsTabBarVisible("today")
    }

    /// Cached/fetched data is shown as soon as any exists; loading and
    /// error+retry only replace the cards when there is nothing cached.
    private var hasCachedData: Bool {
        TodayLogic.hasCachedData(
            diary: diary, goal: goal, workouts: workouts, steps: steps, healthWorkouts: healthWorkouts
        )
    }
    private var showsInitialLoading: Bool {
        TodayLogic.showsInitialLoading(hasLoaded: hasLoaded, hasCachedData: hasCachedData)
    }
    private var showsInitialError: Bool {
        TodayLogic.showsInitialError(hasLoaded: hasLoaded, hasCachedData: hasCachedData, loadError: loadError)
    }

    private var todayNutrition: NutritionValues? {
        TodayLogic.todayNutrition(diary: diary, today: today)
    }

    private var nutritionCard: some View {
        TodayNutritionCard(todayNutrition: todayNutrition, goal: goal, reduceMotion: reduceMotion)
    }

    private var healthOn: Bool {
        HealthSync.isAvailable && HealthSync.syncPersonId() == appState.activePersonId
    }

    private var stepsByHour: [Int: Int] {
        TodayLogic.stepsByHour(steps, today: today)
    }

    private var stepsToday: Int { TodayLogic.stepsToday(steps, today: today) }

    private var stepsAverage: Int {
        TodayLogic.stepsAverage(steps)
    }

    private var stepsCard: some View {
        TodayStepsCard(
            isConnected: healthSync.isConnected, stepsToday: stepsToday,
            stepsAverage: stepsAverage, stepsByHour: stepsByHour, bigStatSize: bigStatSize
        )
    }

    private var weightCard: some View {
        TodayWeightCard(weightPoints: weightPoints, today: today, bigStatSize: bigStatSize)
    }

    private var lastWorkout: WorkoutSummary? {
        TodayLogic.lastWorkout(in: workouts)
    }

    private var newerHealthWorkout: HealthWorkout? {
        TodayLogic.newerHealthWorkout(healthWorkouts: healthWorkouts, lastWorkout: lastWorkout)
    }

    private var lastWorkoutCard: some View {
        TodayLastWorkoutCard(lastWorkout: lastWorkout, newerHealthWorkout: newerHealthWorkout)
    }

    private var heatmapCard: some View {
        TodayHeatmapCard(
            workouts: workouts, healthWorkouts: healthWorkouts, today: today, onOpenCalendar: onOpenCalendar
        )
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
                        Text("Back to workout")
                    } else {
                        Image(systemName: "play.fill")
                        Text("Start workout")
                    }
                }
                .font(.system(.body, weight: .heavy))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 58)
                .background(
                    LiveMood.active.cta,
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
                    Text("Repeat a workout")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(LV.muted)
                        .frame(minHeight: 44)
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
        await gate.run { await performLoad() }
    }

    /// The only place that sets `diary`, so the weight points always match it.
    private func show(_ rows: [DiaryRow]) {
        diary = rows
        weightPoints = TodayLogic.weightPoints(diary: rows)
    }

    private func performLoad() async {
        today = DayString.today
        let person = appState.activePersonId
        let health = HealthSync.isAvailable && HealthSync.syncPersonId() == person
        if diary.isEmpty, let cached: [DiaryRow] = DiskCache.read("diary", person: person) { show(cached) }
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
            show(try await diaryResult)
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
            let from = Calendar.current.date(byAdding: .day, value: -TodayLogic.stepsDays, to: Date()).map(DayString.string(from:)) ?? DayString.today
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
