import SwiftUI

/// Plan preview: days with their exercises and targets, start a live
/// workout from a day, activate/deactivate, delete.
struct PlanDetailView: View {
    let planId: String
    /// Called after an activation change or delete so the list can refresh.
    var onChange: () async -> Void = {}

    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(LiveStore.self) private var live
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState<TrainingPlan> = .idle
    @State private var actionError: String?
    @State private var confirmDelete = false
    @State private var busy = false

    var body: some View {
        ZStack {
            LV.bg.ignoresSafeArea()
            LoadStateView(state: state, retry: load) { plan in
                content(plan)
            }
        }
        .foregroundStyle(LV.text)
        .preferredColorScheme(.dark)
        .alert(
            "Error",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task {
            await exercises.loadIfNeeded()
            if state.isIdle { await load() }
        }
    }

    private func content(_ plan: TrainingPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header(plan)

                Text("Days").lvCaps()
                if plan.days.isEmpty {
                    Text("No days in this plan")
                        .font(.subheadline)
                        .foregroundStyle(LV.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
                } else {
                    ForEach(plan.days) { day in
                        dayCard(plan, day)
                    }
                }

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete plan", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .disabled(busy)
                .confirmationDialog("Delete this plan?", isPresented: $confirmDelete) {
                    Button("Delete plan", role: .destructive) { Task { await delete(plan) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This can't be undone.")
                }
            }
            .padding(16)
        }
        .refreshable { await load() }
        .scrollIndicators(.hidden)
    }

    private func header(_ plan: TrainingPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: plan.name)
                .font(.system(.title3, weight: .bold))
            if !plan.goal.isEmpty {
                Text(verbatim: plan.goal)
                    .font(.subheadline)
                    .foregroundStyle(LV.muted)
            }
            if !plan.notes.isEmpty {
                Text(verbatim: plan.notes)
                    .font(.subheadline)
                    .foregroundStyle(LV.muted)
            }
            HStack(spacing: 8) {
                if plan.isActive { Tag("Active") }
                if let startDate = plan.startDate, let endDate = plan.endDate {
                    Text(verbatim: "\(DayString.short(startDate)) – \(DayString.short(endDate))")
                        .font(.caption)
                        .foregroundStyle(LV.faint)
                } else if let only = plan.startDate ?? plan.endDate {
                    Text(verbatim: DayString.short(only))
                        .font(.caption)
                        .foregroundStyle(LV.faint)
                }
                if let weeks = plan.weeks {
                    let count = weeks
                    Text("\(count) weeks")
                        .font(.caption)
                        .foregroundStyle(LV.faint)
                }
            }
            if live.session != nil {
                Text("Another live workout is in progress.")
                    .font(.caption)
                    .foregroundStyle(LV.faint)
            }
            Button {
                Task { await setActive(plan, !plan.isActive) }
            } label: {
                Label(
                    plan.isActive ? "Deactivate plan" : "Activate plan",
                    systemImage: plan.isActive ? "power" : "bolt.fill"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
            }
            .disabled(busy)
            .padding(.top, 4)
        }
        .padding(14)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func dayCard(_ plan: TrainingPlan, _ day: PlanDay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(verbatim: day.name)
                    .font(.headline)
                if let week = day.week {
                    let count = week
                    Text("Week \(count)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LV.ember.opacity(0.18), in: Capsule())
                        .foregroundStyle(LV.ember)
                }
                Spacer(minLength: 0)
            }
            if !day.notes.isEmpty {
                Text(verbatim: day.notes)
                    .font(.subheadline)
                    .foregroundStyle(LV.muted)
            }
            ForEach(day.exercises) { exercise in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "figure.strengthtraining.traditional")
                        .font(.system(.caption, weight: .bold))
                        .foregroundStyle(LV.ember)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: exercises.name(exercise.exerciseId))
                            .font(.subheadline.weight(.semibold))
                        if let variant = exercise.variant, !variant.isEmpty {
                            Text(verbatim: variant)
                                .font(.caption)
                                .foregroundStyle(LV.muted)
                        }
                        if !exercise.targetSummary.isEmpty {
                            Text(verbatim: exercise.targetSummary)
                                .font(.caption)
                                .foregroundStyle(LV.muted)
                        }
                        if !exercise.progressionTarget.isEmpty {
                            Text(verbatim: exercise.progressionTarget)
                                .font(.caption)
                                .foregroundStyle(LV.faint)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            if day.exercises.isEmpty {
                Text("No exercises")
                    .font(.caption)
                    .foregroundStyle(LV.faint)
            }
            Button {
                startLive(plan: plan, day: day)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .accessibilityHidden(true)
                    Text("Start from this day")
                }
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(.black)
                .background(
                    LinearGradient(colors: [LV.gold, LV.ember], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(LVPress(scale: 0.98))
            .disabled(live.session != nil || day.exercises.isEmpty)
        }
        .padding(14)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// Seeds the live session with this day's exercises and targets. The
    /// draft stays on the phone; it reaches the server only when the
    /// finished workout is explicitly saved (through the outbox).
    private func startLive(plan: TrainingPlan, day: PlanDay) {
        let seed = day.liveExercises(defaultRest: live.defaultRest)
        live.startFromPlanDay(exercises: seed, title: day.name, planId: plan.id, planDayId: day.id)
    }

    private func setActive(_ plan: TrainingPlan, _ active: Bool) async {
        busy = true
        defer { busy = false }
        do {
            try await APIClient.shared.setPlanActive(plan.id, active: active, person: appState.activePersonId)
            await load()
            await onChange()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func delete(_ plan: TrainingPlan) async {
        busy = true
        defer { busy = false }
        do {
            try await APIClient.shared.deletePlan(plan.id, person: appState.activePersonId)
            await onChange()
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func load() async {
        let person = appState.activePersonId
        if state.value == nil, let cached: TrainingPlan = DiskCache.read("plan-" + planId, person: person) {
            state = .loaded(cached)
        } else if state.value == nil {
            state = .loading
        }
        do {
            let plan = try await APIClient.shared.plan(planId, person: person)
            state = .loaded(plan)
        } catch {
            guard !Task.isCancelled else { return }
            if state.value == nil {
                state = .failed(error.localizedDescription)
            } else {
                actionError = error.localizedDescription
            }
        }
    }
}
