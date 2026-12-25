import SwiftUI

/// Calorie plans for the Calories tab: plan cards, the custom-goal row and
/// the turn-off action. Presentation only; the parent owns saving state and
/// performs the goal save / confirmation mutations via the callbacks.
struct CalculatorPlansSection: View {
    let result: Calculator.Result
    let activeKcal: Int?
    let saving: Bool
    let savingPlan: Int?
    let minimumKcal: Int
    let onChoose: (CaloriesLogic.Plan) -> Void
    let onTurnOff: () -> Void

    var body: some View {
        let list = CaloriesLogic.plans(for: result)
        let active = activeKcal
        let matches = list.contains { $0.kcal == active }
        return Section {
            ForEach(list) { plan in
                planCard(plan, isActive: plan.kcal == active)
            }
            if let active, !matches {
                HStack(spacing: 12) {
                    Image(systemName: "target")
                        .foregroundStyle(.tint)
                        .frame(width: 36, height: 36)
                        .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom goal")
                        Text("Doesn't match any plan").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(verbatim: "\(active.grouped) kcal").font(.headline).monospacedDigit()
                    ActiveBadge()
                }
            }
            if active != nil {
                Button("Turn off plan", systemImage: "xmark.circle", role: .destructive) { onTurnOff() }
                    .disabled(saving)
            }
        } header: {
            Text("Choose a calorie plan")
        } footer: {
            if active == nil {
                Text("No active plan. Tap a plan to set it as your daily goal.")
            } else {
                Text("Tap another plan to switch. Tap the active plan or “Turn off plan” to turn it off.")
            }
        }
    }

    private func planCard(_ plan: CaloriesLogic.Plan, isActive: Bool) -> some View {
        Button {
            if isActive {
                onTurnOff()
            } else {
                onChoose(plan)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: plan.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isActive ? .white : plan.color)
                    .frame(width: 36, height: 36)
                    .background(isActive ? plan.color : plan.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.title)
                        .fontWeight(isActive ? .semibold : .regular)
                        .foregroundStyle(.primary)
                    if plan.deficit > 0 {
                        Text("−\(plan.deficit) kcal deficit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if plan.kcal < minimumKcal {
                        Label("Below the recommended minimum", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(plan.kcal.grouped).font(.headline).monospacedDigit().foregroundStyle(.primary)
                    if isActive {
                        ActiveBadge()
                    } else {
                        Text("kcal / day").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Group {
                    if savingPlan == plan.kcal {
                        ProgressView()
                    } else {
                        Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(isActive ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    }
                }
                .frame(width: 28)
                .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        // Turning the active plan off stays possible.
        .disabled(saving || (!isActive && !Limits.dailyGoalKcal.contains(Double(plan.kcal))))
        .listRowBackground(isActive ? plan.color.opacity(0.12) : Color(.secondarySystemGroupedBackground))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityHint(isActive ? Text("Tap to turn off the plan") : Text("Tap to set as your daily goal"))
    }
}

/// Green "Active" capsule on the active calorie plan.
private struct ActiveBadge: View {
    var body: some View {
        Text("Active")
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.green, in: Capsule())
    }
}
