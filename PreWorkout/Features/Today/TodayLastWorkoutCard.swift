import SwiftUI

/// Last-workout card for the Today tab (plus the newer Health row when
/// one exists). Presentation only; the parent owns the workout lists
/// and passes the `TodayLogic` picks in.
struct TodayLastWorkoutCard: View {
    let lastWorkout: WorkoutSummary?
    let newerHealthWorkout: HealthWorkout?

    @ViewBuilder var body: some View {
        if let workout = lastWorkout {
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink {
                    WorkoutDetailView(workoutId: workout.id)
                } label: {
                    TodayCard("Last workout") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: TodayLogic.workoutTitle(workout))
                                    .font(.system(.title3, weight: .bold))
                                    .lineLimit(1)
                                Spacer()
                                Text(verbatim: DayString.label(String(workout.date.prefix(10))))
                                    .font(.system(.footnote))
                                    .foregroundStyle(LV.muted)
                            }
                            // Stacks when large text does not fit in one row.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 14) { stats(workout) }
                                VStack(alignment: .leading, spacing: 4) { stats(workout) }
                            }
                            .font(.system(.footnote))
                            .foregroundStyle(LV.muted)
                            .labelStyle(.titleAndIcon)
                            if !workout.exerciseNames.isEmpty {
                                Text(verbatim: workout.exerciseNames.joined(separator: ", "))
                                    .font(.system(.footnote))
                                    .foregroundStyle(LV.faint)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
                .buttonStyle(LVPress(scale: 0.98))

                if let health = newerHealthWorkout {
                    healthWorkoutRow(health)
                }
            }
        } else if let health = newerHealthWorkout {
            healthWorkoutRow(health)
        } else {
            TodayCard("Last workout", chevron: false) {
                TodayMutedText("No workouts yet. Start your first one below.")
            }
        }
    }

    @ViewBuilder
    private func stats(_ workout: WorkoutSummary) -> some View {
        if let minutes = workout.durationMin {
            Label("\(minutes) min", systemImage: "clock")
        }
        if workout.exerciseCount > 0 {
            Label("\(workout.exerciseCount) exercises", systemImage: "figure.strengthtraining.traditional")
        }
        if workout.setCount > 0 {
            Label("\(workout.setCount) sets", systemImage: "number")
        }
    }

    private func healthWorkoutRow(_ workout: HealthWorkout) -> some View {
        NavigationLink {
            HealthWorkoutDetailView(workout: workout)
        } label: {
            TodayCard("Latest activity from Health") {
                HStack(spacing: 12) {
                    Image(systemName: workout.symbol)
                        .font(.system(.title3))
                        .foregroundStyle(LV.ice)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: workout.title)
                            .font(.system(.callout, weight: .semibold))
                            .lineLimit(1)
                        Text(verbatim: "\(DayString.label(workout.date)) · \(durationText(seconds: workout.durationSec))")
                            .font(.system(.footnote))
                            .foregroundStyle(LV.muted)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }
}
