import SwiftUI

/// Goal-history preview for the Calories tab (shown from two versions up),
/// linking to the full history list. Presentation only; the parent owns the
/// sorted history it passes in.
struct CalculatorHistorySection: View {
    let history: [NutritionGoalVersion]

    @ViewBuilder
    var body: some View {
        if history.count >= 2 {
            Section {
                ForEach(history.prefix(6)) { version in
                    GoalVersionRow(version: version)
                }
                if history.count > 6 {
                    NavigationLink("Full history") { GoalHistoryView(history: history) }
                }
            } header: {
                Text("Goal history")
            }
        }
    }
}

struct GoalVersionRow: View {
    let version: NutritionGoalVersion

    var body: some View {
        LabeledContent {
            if version.isRemoval {
                Text("goal removed").foregroundStyle(.secondary)
            } else {
                Text(GoalFormat.summary(version.kcal, version.protein, version.fat, version.carbs))
                    .font(.footnote)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
        } label: {
            Text(DayString.label(version.validFrom))
        }
    }
}

struct GoalHistoryView: View {
    let history: [NutritionGoalVersion]

    var body: some View {
        List(history) { GoalVersionRow(version: $0) }
            .navigationTitle("Goal history")
            .navigationBarTitleDisplayMode(.inline)
    }
}
