import Foundation

// The snapshot and command types are shared with the phone: SharedWatch/WatchContract.swift.

extension WatchSessionSnapshot {
    /// Sample state for previews only — never shown as live data at runtime.
    static let placeholder = WatchSessionSnapshot(
        exerciseName: "Wyciskanie leżąc",
        exerciseId: nil,
        currentSet: 2,
        plannedSets: 4,
        reps: 8,
        weightKg: 60,
        durationSeconds: nil,
        isSession: nil,
        restEnd: Date().addingTimeInterval(45),
        restPausedRemaining: nil,
        isPaused: false,
        updatedAt: Date()
    )
}
