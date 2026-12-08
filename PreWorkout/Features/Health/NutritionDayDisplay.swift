import SwiftUI

/// Orange warning shown on a day where PreWorkout and Health disagree.
struct HealthConflictIcon: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityLabel(Text("Conflict with Apple Health"))
    }
}

enum NutritionText {
    /// "2100 kcal · B 150 · W 200 · T 70"
    static func summary(_ values: NutritionValues) -> String {
        var parts: [String] = []
        if let kcal = values.kcal { parts.append("\(kcal.short(0)) kcal") }
        if let protein = values.protein { parts.append(String(localized: "P \(protein.short(0))")) }
        if let carbs = values.carbs { parts.append(String(localized: "C \(carbs.short(0))")) }
        if let fat = values.fat { parts.append(String(localized: "F \(fat.short(0))")) }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }
}
