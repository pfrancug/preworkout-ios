import SwiftUI

/// Nutrition summary card for the Today tab: kcal ring + macro bars,
/// or the empty-diary placeholder. Presentation only; the parent owns
/// diary/goal loading and passes `TodayLogic` derivations in.
struct TodayNutritionCard: View {
    let todayNutrition: NutritionValues?
    let goal: NutritionGoal?
    let reduceMotion: Bool
    @ScaledMetric(relativeTo: .title2) private var ringSize: CGFloat = 104

    var body: some View {
        NavigationLink {
            NutritionDaysView()
        } label: {
            TodayCard("Nutrition") {
                if let values = todayNutrition, !values.isEmpty {
                    HStack(spacing: 18) {
                        kcalRing(values.kcal ?? 0, goal: goal?.kcal)
                        VStack(spacing: 10) {
                            macroBar("Protein", values.protein, goal?.protein, LV.ice)
                            macroBar("Carbs", values.carbs, goal?.carbs, LV.gold)
                            macroBar("nutrition.fatSummary", values.fat, goal?.fat, LV.violet)
                        }
                    }
                } else {
                    TodayMutedText("Nothing logged in the diary today.")
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func kcalRing(_ value: Double, goal target: Double?) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 10)
            Circle()
                .trim(from: 0, to: TodayLogic.fraction(value, target))
                .stroke(LV.heroGradient, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(verbatim: value.short(0))
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(verbatim: target.map { "/ \($0.short(0)) kcal" } ?? "kcal")
                    .font(.system(.caption2, weight: .semibold))
                    .foregroundStyle(LV.muted)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: min(ringSize, 150), height: min(ringSize, 150))
        .animation(reduceMotion ? nil : LV.spring, value: value)
    }

    private func macroBar(_ title: LocalizedStringKey, _ value: Double?, _ target: Double?, _ color: Color) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(LV.muted)
                Spacer()
                Text(verbatim: target.map { "\((value ?? 0).short(0)) / \($0.short(0)) g" } ?? "\((value ?? 0).short(0)) g")
                    .font(.system(.caption, weight: .semibold))
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(color)
                        .frame(width: max(proxy.size.width * TodayLogic.fraction(value ?? 0, target), (value ?? 0) > 0 ? 4 : 0))
                }
            }
            .frame(height: 6)
        }
    }
}
