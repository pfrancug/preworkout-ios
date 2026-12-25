import SwiftUI

/// Daily-goal editor for the Calories tab. Presentation only; the parent
/// owns the goal load state and performs refresh/save/remove mutations via
/// the callbacks, passing the `$goal` binding in for the fields.
struct CalculatorGoalSection: View {
    let goalState: LoadState<NutritionGoal?>
    @Binding var goal: NutritionGoalInput
    let saving: Bool
    let savingPlan: Int?
    let error: String?
    let minimumKcal: Int
    let onRetry: () -> Void
    let onSave: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Section {
            switch goalState {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity)
            case .failed(let message):
                ErrorText(message: message)
                Button("Try again") { onRetry() }
            case .loaded(let current):
                if let current, let updated = current.updatedAt {
                    LabeledContent("Saved goal") {
                        Text(GoalFormat.summary(current.kcal, current.protein, current.fat, current.carbs))
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityHint(Text(DayString.label(String(updated.prefix(10)))))
                }
                DecimalField("Calories", value: $goal.kcal, unit: "kcal", limit: Limits.dailyGoalKcal)
                DecimalField("Protein", value: $goal.protein, unit: "g", limit: Limits.goalMacroGrams)
                DecimalField("nutrition.fatGoalField", value: $goal.fat, unit: "g", limit: Limits.goalMacroGrams)
                DecimalField("Carbs", value: $goal.carbs, unit: "g", limit: Limits.goalMacroGrams)
                Button {
                    onSave()
                } label: {
                    HStack {
                        Text("Save goal").bold()
                        Spacer()
                        if saving && savingPlan == nil { ProgressView() }
                    }
                }
                .disabled(saving || (goal.kcal ?? 0) <= 0)
                if (goal.kcal ?? 0) <= 0 {
                    Text("Enter the daily goal calories to save.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if current != nil {
                    Button("Remove goal", role: .destructive) { onRemove() }
                        .disabled(saving)
                }
                if let kcal = goal.kcal, Limits.dailyGoalKcal.contains(kcal), kcal < Double(minimumKcal) {
                    Label("Below the recommended minimum", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let error { ErrorText(message: error) }
            }
        } header: {
            Text("Daily goal")
        } footer: {
            Text("A day counts as on target when the value is within ±10% of the goal. Macros are optional. Goal changes are kept in the history.")
        }
    }
}
