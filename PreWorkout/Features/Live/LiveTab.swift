import SwiftUI

/// Tab "Live": the running workout, or the start screen when nothing runs.
struct LiveTab: View {
    @Environment(LiveStore.self) private var live

    var body: some View {
        ZStack {
            if live.session != nil {
                LiveWorkoutView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                LiveStartView()
                    .transition(.opacity)
            }
        }
        .animation(LV.spring, value: live.session == nil)
        .toolbarBackground(LV.bg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
        .keepsTabBarVisible("live")
    }
}

/// Start screen: one big orb to start right away, recent workouts to repeat.
struct LiveStartView: View {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var library
    @State private var previous: [WorkoutSummary] = []
    @State private var showPrevious = false
    @State private var loadingId: String?
    @State private var error: String?
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var startIconSize: CGFloat = 46

    var body: some View {
        ZStack {
            LiveAmbient(mood: .active)
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 40)
                    VStack(spacing: 8) {
                        Text("Live workout").lvCaps()
                        Text(verbatim: DayString.dayLong(DayString.today))
                            .font(.system(.subheadline))
                            .foregroundStyle(LV.muted)
                    }
                    ZStack {
                        Circle()
                            .stroke(LV.ember.opacity(0.25), lineWidth: 1.5)
                            .frame(width: 210, height: 210)
                            .scaleEffect(pulse ? 1.08 : 0.96)
                            .opacity(pulse ? 0.2 : 0.8)
                        Circle()
                            .stroke(LV.flame.opacity(0.18), lineWidth: 1)
                            .frame(width: 250, height: 250)
                            .scaleEffect(pulse ? 1.04 : 0.98)
                        LVOrb(mood: .active, size: 150, label: "live.start") {
                            live.tap()
                            live.start()
                        } content: {
                            VStack(spacing: 2) {
                                Image(systemName: "play.fill").font(.system(size: startIconSize)).offset(x: 4)
                                Text("live.start").font(.system(.subheadline, weight: .heavy)).textCase(.uppercase).tracking(1.5)
                            }
                        }
                    }
                    .frame(height: 290)
                    .padding(.top, 24)
                    Text("Add exercises as you go. Rest, timers and sets are tracked for you.")
                        .font(.system(.subheadline))
                        .foregroundStyle(LV.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                        .padding(.top, 16)

                    restPicker
                        .frame(maxWidth: 460)
                        .padding(.top, 28)

                    if let last = previous.first {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Repeat a workout").lvCaps()
                            repeatRow(last)
                            if previous.count > 1 {
                                Button {
                                    live.tap()
                                    showPrevious = true
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "clock.arrow.circlepath")
                                        Text("Previous")
                                    }
                                    .font(.system(.subheadline, weight: .semibold))
                                    .foregroundStyle(LV.muted)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                }
                                .buttonStyle(LVPress(scale: 0.97))
                                .disabled(loadingId != nil)
                            }
                        }
                        .frame(maxWidth: 460)
                        .padding(.top, 28)
                    }
                    if let error {
                        Text(verbatim: error).font(.footnote).foregroundStyle(LV.danger).padding(.top, 12)
                    }
                    Spacer(minLength: 30)
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
        }
        .foregroundStyle(LV.text)
        .preferredColorScheme(.dark)
        .task { await loadRecent() }
        .sheet(isPresented: $showPrevious) { previousSheet }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { pulse = true }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                pulse = false
            } else {
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { pulse = true }
            }
        }
    }

    /// Default rest for the new workout (same setting as the one in the workout menu).
    private var restPicker: some View {
        @Bindable var store = live
        return HStack(spacing: 12) {
            Image(systemName: "timer")
                .font(.system(.callout, weight: .bold))
                .frame(width: 40, height: 40)
                .background(LV.ice.opacity(0.18), in: Circle())
                .foregroundStyle(LV.ice)
            VStack(alignment: .leading, spacing: 2) {
                Text("Default rest").font(.system(.callout, weight: .semibold))
                Text("For new exercises in this workout.")
                    .font(.system(.footnote))
                    .foregroundStyle(LV.muted)
            }
            Spacer(minLength: 8)
            Picker(selection: $store.defaultRest) {
                ForEach(Self.restPresets(including: store.defaultRest), id: \.self) { sec in
                    Text(verbatim: Clock.text(Double(sec))).tag(sec)
                }
            } label: {
                Text("Default rest")
            }
            .pickerStyle(.menu)
            .tint(LV.text)
        }
        .padding(12)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private static func restPresets(including current: Int) -> [Int] {
        Array(Set([30, 45, 60, 75, 90, 120, 150, 180, 240, 300, current])).sorted()
    }

    private var previousSheet: some View {
        NavigationStack {
            List(previous) { w in
                Button {
                    showPrevious = false
                    Task { await repeatWorkout(w) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: w.title.isEmpty ? w.exerciseNames.prefix(3).joined(separator: ", ") : w.title)
                            .font(.system(.callout, weight: .semibold))
                            .lineLimit(1)
                        Text(verbatim: "\(DayString.short(w.date)) · \(w.exerciseNames.prefix(4).joined(separator: ", "))")
                            .font(.system(.footnote))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .tint(.primary)
            }
            .navigationTitle("Previous workouts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("common.doneButton") { showPrevious = false } }
            }
        }
        .appSheet([.medium, .large])
    }

    private func repeatRow(_ w: WorkoutSummary) -> some View {
        Button {
            Task { await repeatWorkout(w) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(.callout, weight: .bold))
                    .frame(width: 40, height: 40)
                    .background(LV.ember.opacity(0.18), in: Circle())
                    .foregroundStyle(LV.ember)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: w.title.isEmpty ? w.exerciseNames.prefix(3).joined(separator: ", ") : w.title)
                        .font(.system(.callout, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: "\(DayString.short(w.date)) · \(w.exerciseNames.prefix(4).joined(separator: ", "))")
                        .font(.system(.footnote))
                        .foregroundStyle(LV.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if loadingId == w.id {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right").foregroundStyle(LV.faint)
                }
            }
            .padding(12)
            .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(LVPress(scale: 0.97))
        .disabled(loadingId != nil)
    }

    private func loadRecent() async {
        let person = appState.activePersonId
        if previous.isEmpty, let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) {
            previous = Self.repeatable(cached)
        }
        guard let list = try? await APIClient.shared.workouts(person: person) else { return }
        previous = Self.repeatable(list)
    }

    /// Workouts with exercises, newest first (the last 40 are enough to repeat).
    private static func repeatable(_ list: [WorkoutSummary]) -> [WorkoutSummary] {
        Array(list.filter { $0.exerciseCount > 0 }.sorted { $0.date > $1.date }.prefix(40))
    }

    /// Same exercises, order, supersets and set count; the first working set
    /// of last time is the starting point for each exercise.
    private func repeatWorkout(_ summary: WorkoutSummary) async {
        loadingId = summary.id
        defer { loadingId = nil }
        do {
            let workout = try await APIClient.shared.workout(summary.id, person: appState.activePersonId)
            let exercises = workout.exercises.map { we -> LiveExercise in
                var item = we
                item.id = newId()
                var e = LiveExercise(item: item, defaultRest: live.defaultRest)
                if we.isSession {
                    e.plannedSets = 1
                    e.restSeconds = 0
                    e.pending = WorkoutSet()
                } else {
                    e.plannedSets = max(1, we.sets.filter { !$0.isWarmup }.count)
                    if var first = we.sets.first(where: { !$0.isWarmup }) ?? we.sets.first {
                        first.notes = ""
                        first.restSeconds = nil
                        first.isWarmup = false
                        e.pending = first
                    }
                    if let rest = we.sets.compactMap(\.restSeconds).first, rest > 0 { e.restSeconds = rest }
                }
                return e
            }
            live.tap()
            live.start(exercises: exercises, title: workout.title)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
