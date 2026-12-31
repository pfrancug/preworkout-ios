import SwiftUI

/// Rest stage: DONE chip for the set just logged, the countdown ring and
/// what's NEXT. Presentation only; the parent owns the sheet, and name
/// resolution and the store update behind `onAdjustRest`.
struct LiveRestStage: View {
    let session: LiveSession
    let now: Double
    let nameOf: (LiveExercise) -> String
    let onEditLast: (Int, Int) -> Void
    let onAdjustRest: (Int) -> Void
    let onOpenNext: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var restTimerSize: CGFloat = 84

    var body: some View {
        let rest = session.rest ?? LiveRest(startedAt: now, durationSec: 0, itemId: "", setIndex: 0)
        let left = rest.remaining(now)
        let over = left <= 0
        let lastIndex = session.exercises.firstIndex { $0.item.id == rest.itemId }
        let lastSet = lastIndex.flatMap { session.exercises[$0].item.sets[safe: rest.setIndex] }
        return VStack(spacing: 0) {
            if let lastIndex, let lastSet {
                let setNumber = rest.setIndex + 1
                Button {
                    onEditLast(lastIndex, rest.setIndex)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark")
                            .font(.system(.footnote, weight: .heavy))
                            .foregroundStyle(.black)
                            .frame(width: 28, height: 28)
                            .background(LV.lime, in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Set \(setNumber) done").font(.system(.footnote, weight: .bold)).foregroundStyle(LV.lime)
                            Text(verbatim: "\(nameOf(session.exercises[lastIndex])) · \(LiveFormat.set(lastSet))")
                                .font(.system(.footnote)).foregroundStyle(LV.muted).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text("Fix").font(.system(.footnote, weight: .semibold)).foregroundStyle(LV.muted)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 16)
                    .frame(height: 54)
                    .lvGlass(Capsule())
                }
                .buttonStyle(LVPress(scale: 0.97))
            }
            Spacer(minLength: 12)
            VStack(spacing: 18) {
                LVRing(size: 280, stroke: 16, progress: over ? 1 : left / max(1, rest.durationSec),
                       from: over ? LV.ember : LV.ice, to: over ? LV.flame : LV.violet) {
                    Group {
                        if over { Text("Time to start") } else if rest.pausedRemaining != nil { Text("Rest (paused)") } else { Text("Rest") }
                    }
                    .lvCaps(over ? LV.gold : LV.muted)
                    Text(verbatim: Clock.text(left))
                        .font(.system(size: restTimerSize, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .foregroundStyle(over ? LV.gold : LV.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(verbatim: "/ \(Clock.text(rest.durationSec))")
                        .font(.system(.subheadline)).foregroundStyle(LV.muted).monospacedDigit()
                }
                .scaleEffect(over && Int(now / 1000) % 2 == 0 ? 1.02 : 1)
                .animation(.easeInOut(duration: 0.5), value: Int(now / 1000))
                HStack(spacing: 12) {
                    LVPill(action: { onAdjustRest(-LiveSession.restStep) }) {
                        Text(verbatim: "−15").monospacedDigit().frame(width: 48)
                    }
                    .accessibilityLabel(Text("Rest 15 seconds shorter"))
                    LVPill(action: { onAdjustRest(LiveSession.restStep) }) {
                        Text(verbatim: "+15").monospacedDigit().frame(width: 48)
                    }
                    .accessibilityLabel(Text("Rest 15 seconds longer"))
                }
            }
            Spacer(minLength: 12)
            if let next = LiveWorkoutLogic.upNext(session) {
                let (e, setNo) = next
                NextCard(
                    caption: Text("Up next"),
                    name: nameOf(e),
                    detail: [String(localized: "Set \(setNo) of \(max(e.plannedSets, setNo))"), LiveFormat.pendingText(e)].compactMap { $0 }.joined(separator: " · "),
                    action: onOpenNext
                )
            }
        }
    }
}
