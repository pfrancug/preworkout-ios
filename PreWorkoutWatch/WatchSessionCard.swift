import SwiftUI

/// The one glanceable card: phase eyebrow, exercise, set number and target;
/// the rest ring replaces the mid-block when a rest is running, paused or
/// just over. Pure value view — no store, no session, safe in previews.
///
/// Readable in under a second: eyebrow (state), exercise name (title3,
/// max two lines), set line, target. Everything else (commands, freshness)
/// lives outside the card, so the wrist raise shows the same four lines
/// regardless of which state the session is in.
struct WatchSessionCard: View {
    let snapshot: WatchSessionSnapshot
    /// Rest already fired its end haptic (store-plumbed takeover, B-W4-1).
    var isRestOver: Bool = false

    private var phase: WatchPhase {
        WatchPhase.of(snapshot: snapshot, isRestOver: isRestOver)
    }

    var body: some View {
        VStack(spacing: WV.innerGap) {
            Label {
                Text(phase.label)
            } icon: {
                Image(systemName: phase.symbol)
            }
            .wvCaps(phase.accent)

            Text(snapshot.exerciseName)
                .font(.system(.title3, weight: .heavy))
                .foregroundStyle(WV.text)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            if phase == .ended {
                // Terminal: the phone finished or discarded the session.
                // No set, no target, no rest — nothing here is still true.
                Text("Finished on your iPhone.")
                    .font(.system(.caption2))
                    .foregroundStyle(WV.muted)
                    .multilineTextAlignment(.center)
            } else {
                setLine
                    .font(.system(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(WV.muted)

                if snapshot.isExerciseDone != true { targetLine }

                if showsRest {
                    WatchRestRing(
                        restEnd: snapshot.isPaused ? nil : snapshot.restEnd,
                        pausedRemaining: snapshot.restPausedRemaining,
                        isOver: isRestOver && !snapshot.isPaused
                    )
                    .padding(.top, 2)
                } else if snapshot.isExerciseDone == true {
                    Text("Choose the next exercise on your iPhone.")
                        .font(.system(.caption2))
                        .foregroundStyle(WV.muted)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(.horizontal, WV.pad)
        .padding(.vertical, WV.pad + 2)
        .frame(maxWidth: .infinity)
        .wvGlass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The set being done, or the finished count after the last one. A
    /// session-type exercise has no sets, and a new workout has no exercise yet.
    @ViewBuilder
    private var setLine: some View {
        if snapshot.isSession == true || snapshot.plannedSets == 0 {
            EmptyView()
        } else if snapshot.isExerciseDone == true {
            Text("Sets done: \(snapshot.currentSet) of \(snapshot.plannedSets)")
        } else {
            Text("Now: set \(snapshot.currentSet) of \(snapshot.plannedSets)")
        }
    }

    /// Rest is shown from the snapshot fields only, one `m:ss` format for
    /// both branches (B-W4-1), plus the takeover state once the observed
    /// rest has ended.
    private var showsRest: Bool {
        snapshot.restPausedRemaining != nil
            || (snapshot.restEnd != nil && !snapshot.isPaused)
    }

    /// Set target: reps, weight and timed duration, all as sent by the
    /// phone — nothing is invented or editable here (plan non-goal).
    @ViewBuilder
    private var targetLine: some View {
        if snapshot.hasKnownTarget {
            HStack(spacing: WV.innerGap + 2) {
                if let reps = snapshot.reps {
                    Text("\(reps) reps")
                }
                if let kilograms = snapshot.weightKg {
                    Text("\(WatchFormat.weight(kilograms)) kg")
                }
                if let seconds = snapshot.durationSeconds {
                    Text("Time \(WatchFormat.clock(seconds))")
                }
            }
            .font(.system(.caption, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(WV.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }
}

#Preview("Live") {
    WatchSessionCard(
        snapshot: WatchSessionSnapshot(
            exerciseName: "Bench press", exerciseId: nil, currentSet: 2, plannedSets: 4,
            reps: 8, weightKg: 60, durationSeconds: nil, isSession: nil,
            restEnd: nil, restPausedRemaining: nil, isPaused: false, updatedAt: Date()
        )
    )
}

#Preview("Rest") {
    WatchSessionCard(snapshot: .placeholder)
}
