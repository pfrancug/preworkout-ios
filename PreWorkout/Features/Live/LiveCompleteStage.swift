import SwiftUI

/// Complete stage: the done/skipped hero for the current exercise, its
/// set/reps/best summary, restore or one-more-set actions and what's NEXT.
/// Presentation only; the parent owns the store updates and name resolution
/// behind the callbacks.
struct LiveCompleteStage: View {
    let exercise: LiveExercise
    let index: Int
    let session: LiveSession
    let nameOf: (LiveExercise) -> String
    let onRestore: () -> Void
    let onAddOneMore: () -> Void
    let onAddExercise: () -> Void
    let onNext: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var doneIconSize: CGFloat = 48
    @ScaledMetric(relativeTo: .largeTitle) private var skippedIconSize: CGFloat = 44

    var body: some View {
        let allDone = session.nextOpenIndex(after: index) == nil
        let sets = exercise.item.sets
        let count = sets.count
        let reps = sets.reduce(0) { $0 + ($1.reps ?? 0) }
        let best = sets.compactMap(\.weightKg).max() ?? 0
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 0) {
                if exercise.status == .skipped {
                    Image(systemName: "forward.end")
                        .font(.system(size: skippedIconSize, weight: .heavy))
                        .foregroundStyle(LV.text)
                        .frame(width: 112, height: 112)
                        .lvGlass(Circle())
                } else {
                    Image(systemName: allDone ? "flag.checkered" : "checkmark")
                        .font(.system(size: doneIconSize, weight: .heavy))
                        .foregroundStyle(.black)
                        .frame(width: 112, height: 112)
                        .background(LiveMood.done.cta, in: Circle())
                        .shadow(color: LV.lime.opacity(0.6), radius: 40)
                }
                Group {
                    if exercise.status == .skipped { Text("Skipped") } else if allDone { Text("All done") } else { Text("Exercise done") }
                }
                .lvCaps()
                .padding(.top, 24)
                Text(verbatim: nameOf(exercise))
                    .font(.system(.title, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                if exercise.item.isSession, exercise.status != .skipped {
                    Text(SessionFormat.summary(exercise.item))
                        .font(.system(.subheadline)).foregroundStyle(LV.muted).monospacedDigit()
                        .padding(.top, 8)
                } else if count > 0 {
                    HStack(spacing: 6) {
                        Text("\(count) sets")
                        if reps > 0 { Text(verbatim: "· \(reps)"); Text("reps") }
                        if best > 0 { Text(verbatim: "· \(best.short(2)) kg") }
                    }
                    .font(.system(.subheadline)).foregroundStyle(LV.muted).monospacedDigit()
                    .padding(.top, 8)
                }
                HStack(spacing: 10) {
                    if exercise.status == .skipped {
                        // Skipped exercises only offer restore, never "one more set".
                        LVPill(action: onRestore) {
                            Image(systemName: "arrow.uturn.backward")
                            Text("Restore")
                        }
                    } else if !exercise.item.isSession {
                        // One more set = set N+1 of N+1, never back to set 1.
                        LVPill(action: onAddOneMore) {
                            Image(systemName: "plus")
                            Text("One more set")
                        }
                    }
                    LVPill(action: onAddExercise) {
                        Image(systemName: "plus")
                        Text("Exercise")
                    }
                }
                .padding(.top, 22)
            }
            Spacer()
            if !allDone, let upcoming = LiveWorkoutLogic.upNext(session) {
                let next = upcoming.0
                NextCard(
                    caption: Text("Up next"),
                    name: nameOf(next),
                    detail: next.item.isSession
                        ? String(localized: "Session")
                        : [String(localized: "\(next.plannedSets) sets"), LiveFormat.pendingText(next)].compactMap { $0 }.joined(separator: " · "),
                    action: onNext
                )
            }
        }
    }
}
