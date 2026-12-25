import SwiftUI

/// Last-12-weeks heatmap card for the Today tab. Presentation only;
/// the parent owns the workout lists and the calendar navigation.
struct TodayHeatmapCard: View {
    let workouts: [WorkoutSummary]
    let healthWorkouts: [HealthWorkout]
    let today: String
    let onOpenCalendar: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let calendar = TodayLogic.mondayCalendar
        let window = TodayLogic.heatmapWindow(
            weeks: TodayLogic.heatmapWeeks, now: DayString.date(from: today) ?? Date(), calendar: calendar
        )
        let start = window.start
        let mine = TodayLogic.workoutDays(in: workouts)
        let health = TodayLogic.healthDays(in: healthWorkouts)
        let todayKey = today
        let thisWeekKey = DayString.string(from: window.thisWeek)
        let inWeek = TodayLogic.workoutDaysThisWeek(
            mine: mine, health: health, thisWeekKey: thisWeekKey, todayKey: todayKey
        )
        return Button(action: onOpenCalendar) {
            TodayCard("Last 12 weeks") {
                HStack(spacing: 4) {
                    ForEach(0..<TodayLogic.heatmapWeeks, id: \.self) { week in
                        VStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { day in
                                cell(
                                    calendar.date(byAdding: .day, value: week * 7 + day, to: start),
                                    todayKey: todayKey, mine: mine, health: health
                                )
                            }
                        }
                    }
                }
                HStack {
                    Text("Workout days this week")
                        .font(.system(.footnote))
                        .foregroundStyle(LV.muted)
                    Spacer()
                    Text(verbatim: "\(inWeek)")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .monospacedDigit()
                }
                if !health.isEmpty {
                    HStack(spacing: 14) {
                        legend("PreWorkout", LV.ember)
                        legend("Health", LV.ice)
                    }
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Last 12 weeks"))
        .accessibilityValue(Text("Workout days this week: \(inWeek)"))
        .accessibilityAction { onOpenCalendar() }
    }

    private func legend(_ title: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color.opacity(0.8))
                .frame(width: 9, height: 9)
            Text(title)
                .font(.system(.caption2))
                .foregroundStyle(LV.muted)
        }
    }

    private func cell(_ date: Date?, todayKey: String, mine: [String: Int], health: [String: Int]) -> some View {
        let key = date.map { DayString.string(from: $0) } ?? ""
        let future = key > todayKey
        let count = mine[key] ?? 0
        let fill: Color
        if future {
            fill = .clear
        } else if count > 0 {
            fill = LV.ember.opacity(count == 1 ? 0.6 : 1)
        } else if (health[key] ?? 0) > 0 {
            fill = LV.ice.opacity(0.55)
        } else {
            fill = Color.white.opacity(0.07)
        }
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(key == todayKey ? Color.white : Color.clear, lineWidth: 1.5)
            )
            .overlay {
                // Health-only days also get a dot when colour alone is not enough.
                if differentiateWithoutColor, !future, count == 0, (health[key] ?? 0) > 0 {
                    Circle().fill(Color.white).frame(width: 5, height: 5)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
    }
}
