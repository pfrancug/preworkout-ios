import SwiftUI

/// A workout recorded by another app (Apple Watch, Strava...) and imported from Apple Health.
struct HealthWorkoutDetailView: View {
    let workout: HealthWorkout

    var body: some View {
        List {
            Section {
                LabeledContent("Date") {
                    Text(verbatim: DayString.dayLong(workout.date))
                }
                if let time = workout.timeText {
                    LabeledContent("common.clockTime") { Text(verbatim: time).monospacedDigit() }
                }
                LabeledContent("Duration") {
                    Text(verbatim: durationText(seconds: workout.durationSec)).monospacedDigit()
                }
                if let meters = workout.distanceM, meters > 0 {
                    LabeledContent("Distance") { Text(verbatim: HealthWorkoutFormat.distance(meters)).monospacedDigit() }
                    if let pace = HealthWorkoutFormat.pace(seconds: workout.durationSec, meters: meters) {
                        LabeledContent("Pace") { Text(verbatim: pace).monospacedDigit() }
                    }
                }
                if let kcal = workout.kcal, kcal > 0 {
                    LabeledContent("Active calories") { Text(verbatim: "\(kcal.short(0)) kcal").monospacedDigit() }
                }
            }

            if workout.avgHr != nil || workout.maxHr != nil {
                Section("Heart rate") {
                    if let avg = workout.avgHr {
                        LabeledContent("healthWorkout.average") { Text(verbatim: "\(avg.short(0)) bpm").monospacedDigit() }
                    }
                    if let max = workout.maxHr {
                        LabeledContent("Maximum") { Text(verbatim: "\(max.short(0)) bpm").monospacedDigit() }
                    }
                    if let min = workout.minHr {
                        LabeledContent("Minimum") { Text(verbatim: "\(min.short(0)) bpm").monospacedDigit() }
                    }
                }
            }

            if hasMore {
                Section {
                    if let elevation = workout.elevationM, elevation > 0 {
                        LabeledContent("Elevation gain") { Text(verbatim: "\(elevation.short(0)) m").monospacedDigit() }
                    }
                    if let steps = workout.stepCount, steps > 0 {
                        LabeledContent("Steps") { Text(verbatim: Int(steps).formatted()).monospacedDigit() }
                    }
                    if let strokes = workout.swimStrokes, strokes > 0 {
                        LabeledContent("Swim strokes") { Text(verbatim: Int(strokes).formatted()).monospacedDigit() }
                    }
                    if let indoor = workout.indoor {
                        LabeledContent("Location") {
                            indoor ? Text("Indoor") : Text("Outdoor")
                        }
                    }
                }
            }

            Section {
                if !workout.sourceName.isEmpty {
                    LabeledContent("Source") { Text(verbatim: workout.sourceName) }
                }
                if !workout.device.isEmpty {
                    LabeledContent("Device") { Text(verbatim: workout.device) }
                }
            } footer: {
                Text("Imported from Apple Health. Edit this workout in the app that recorded it.")
            }
        }
        .navigationTitle(Text(verbatim: workout.title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasMore: Bool {
        (workout.elevationM ?? 0) > 0 || (workout.stepCount ?? 0) > 0
            || (workout.swimStrokes ?? 0) > 0 || workout.indoor != nil
    }
}

/// History row of a Health workout.
struct HealthWorkoutRow: View {
    let workout: HealthWorkout

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label {
                    Text(verbatim: workout.title)
                        .font(.headline)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: workout.symbol)
                        .foregroundStyle(.cyan)
                }
                Spacer()
                Text(DayString.short(workout.date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text(verbatim: durationText(seconds: workout.durationSec))
                if let meters = workout.distanceM, meters > 0 {
                    Text(verbatim: HealthWorkoutFormat.distance(meters))
                }
                if let kcal = workout.kcal, kcal > 0 {
                    Text(verbatim: "\(kcal.short(0)) kcal")
                }
                if let avg = workout.avgHr {
                    Label {
                        Text(verbatim: avg.short(0))
                    } icon: {
                        Image(systemName: "heart.fill")
                    }
                }
                Spacer()
                Text("Health")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.cyan.opacity(0.18), in: Capsule())
                    .foregroundStyle(.cyan)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
    }
}

enum HealthWorkoutFormat {
    static func distance(_ meters: Double) -> String {
        meters >= 1000 ? "\((meters / 1000).short(2)) km" : "\(meters.short(0)) m"
    }

    /// "5:12 /km" for runs and walks of at least 500 m.
    static func pace(seconds: Double, meters: Double) -> String? {
        guard meters >= 500, seconds > 0 else { return nil }
        let perKm = seconds / (meters / 1000)
        return durationText(seconds: perKm) + " /km"
    }
}
