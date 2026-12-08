import SwiftUI

/// Equation disclosure for the Calories tab (how the numbers are calculated).
/// Presentation only; the parent owns the expansion state and passes its
/// binding in.
struct CalculatorEquationSection: View {
    @Binding var showEquation: Bool

    var body: some View {
        Section {
            DisclosureGroup("How is this calculated?", isExpanded: $showEquation) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The Mifflin-St Jeor equation is considered the most accurate for calculating basal metabolic rate (BMR).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Male").font(.footnote.bold())
                        Text("BMR = 10 × kg + 6.25 × cm − 5 × age + 5")
                            .font(.footnote.monospaced())
                        Text("Female").font(.footnote.bold()).padding(.top, 4)
                        Text("BMR = 10 × kg + 6.25 × cm − 5 × age − 161")
                            .font(.footnote.monospaced())
                    }
                    Text("TDEE = BMR × activity factor")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }
}
