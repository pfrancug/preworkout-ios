import SwiftUI

/// Training plans: list of the person's plans (entry point is the
/// "Plany treningowe" row at the top of the Workouts tab).
struct PlansView: View {
    @Environment(AppState.self) private var appState
    @State private var state: LoadState<[TrainingPlanSummary]> = .idle
    @State private var creating = false
    @State private var actionError: String?

    var body: some View {
        ZStack {
            LV.bg.ignoresSafeArea()
            LoadStateView(state: state, retry: load) { plans in
                content(plans)
            }
        }
        .foregroundStyle(LV.text)
        .preferredColorScheme(.dark)
        .navigationTitle("Training plans")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New plan", systemImage: "plus") { creating = true }
            }
        }
        .sheet(isPresented: $creating) {
            PlanEditorView {
                Task { await load() }
            }
        }
        .alert(
            "Error",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task {
            if state.isIdle { await load() }
        }
    }

    private func content(_ plans: [TrainingPlanSummary]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if plans.isEmpty {
                    ContentUnavailableView {
                        Label("No plans", systemImage: "calendar.badge.clock")
                    } description: {
                        Text("Create a plan from scratch or from a saved workout and start a workout from a chosen day.")
                    } actions: {
                        Button("New plan") { creating = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    Text("Your plans").lvCaps()
                    ForEach(plans) { plan in
                        NavigationLink {
                            PlanDetailView(planId: plan.id, onChange: load)
                        } label: {
                            row(plan)
                        }
                        .buttonStyle(LVPress(scale: 0.98))
                    }
                }
            }
            .padding(16)
        }
        .refreshable { await load() }
        .scrollIndicators(.hidden)
    }

    private func row(_ plan: TrainingPlanSummary) -> some View {
        let count = plan.dayCount
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: plan.name)
                        .font(.headline)
                        .lineLimit(1)
                    if plan.isActive { Tag("Active") }
                }
                if !plan.goal.isEmpty {
                    Text(verbatim: plan.goal)
                        .font(.subheadline)
                        .foregroundStyle(LV.muted)
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    Text("\(count) days")
                    Text(verbatim: "·")
                    Text(verbatim: DayString.short(String(plan.updatedAt.prefix(10))))
                }
                .font(.caption)
                .foregroundStyle(LV.faint)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(LV.faint)
                .accessibilityHidden(true)
        }
        .padding(14)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func load() async {
        let person = appState.activePersonId
        if state.value == nil, let cached: [TrainingPlanSummary] = DiskCache.read("plans", person: person) {
            state = .loaded(cached)
        } else if state.value == nil {
            state = .loading
        }
        do {
            let list = try await APIClient.shared.plans(person: person)
            state = .loaded(list)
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
