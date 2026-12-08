import SwiftUI

/// TDEE + BMR result for the Calories tab. Presentation only; the parent
/// derives `Calculator.Result` from its cache and passes it in.
struct CalculatorResultSection: View {
    let result: Calculator.Result
    @ScaledMetric(relativeTo: .largeTitle) private var tdeeNumberSize: CGFloat = 52

    var body: some View {
        Section {
            VStack(spacing: 4) {
                Text("Daily energy expenditure (TDEE)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(result.maintain.grouped)
                    .font(.system(size: tdeeNumberSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: result.maintain)
                Text("kcal / day")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            LabeledContent("Basal metabolic rate (BMR)") {
                Text(verbatim: "\(result.bmr.grouped) kcal").monospacedDigit()
            }
        }
    }
}
