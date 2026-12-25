import SwiftUI

/// Rest countdown ring (milestone 4, preserved from the phone's
/// `LVRing` rest stage): gradient arc, glowing track, `m:ss` in the middle.
///
/// Progress is computed from a locally observed window: the first tick that
/// sees a given `restEnd` in the future records it as the window start, so
/// the arc depletes from the leftover the watch actually witnessed. A rest
/// joined mid-way starts full and drains to zero — the watch never claims a
/// proportion it cannot know (the snapshot carries no total rest duration
/// yet; see design spec requirement R3). Paused rests show the frozen
/// remaining and never fire.
struct WatchRestRing: View {
    /// End of the running rest (nil while paused or over).
    var restEnd: Date?
    /// Frozen seconds left while the phone-side rest is paused.
    var pausedRemaining: Int?
    /// A rest the store already played its end haptic for (takeover).
    var isOver = false

    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 116
    @State private var window: Window?

    /// The observed rest window; `from` is when the watch first saw this
    /// exact `end` in the future, so `end - from` is the witnessed total.
    private struct Window: Equatable {
        var end: Date
        var from: Date
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ring(now: context.date)
        }
        .onAppear { observe(now: Date()) }
        .onChange(of: restEnd) { _, _ in observe(now: Date()) }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("watch.restRing")
        .accessibilityLabel(Text(isOver ? "Rest is over" : ringLabel))
        .accessibilityValue(Text(WatchFormat.clock(remaining(now: Date()))))
    }

    private func ring(now: Date) -> some View {
        let left = remaining(now: now)
        let total = totalSeconds(now: now, remaining: left)
        let progress = total > 0 ? min(1, max(0, Double(left) / Double(total))) : 0
        let shown = isOver ? 1 : progress
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 8)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(gradient,
                        style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: (isOver ? WV.gold : WV.ice).opacity(0.45), radius: 6)
            VStack(spacing: 0) {
                Text(WatchFormat.clock(left))
                    .font(.system(.title2, design: .rounded).weight(.heavy))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(isOver ? WV.gold : WV.text)
                Text(ringLabel)
                    .font(.system(.caption2, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(WV.muted)
            }
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: 0.3), value: shown)
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: isOver ? [WV.ember, WV.flame] : [WV.ice, WV.violet],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// One wording per ring state: running, paused, over.
    private var ringLabel: LocalizedStringKey {
        if isOver { return "Rest is over" }
        if pausedRemaining != nil { return "Rest (paused)" }
        return "Rest"
    }

    private func remaining(now: Date) -> Int {
        if let pausedRemaining { return max(0, pausedRemaining) }
        guard let restEnd else { return 0 }
        return WatchFormat.secondsRemaining(until: restEnd, now: now)
    }

    /// Witnessed total, falling back to the current leftover so the arc
    /// starts full instead of rendering an arbitrary fraction.
    private func totalSeconds(now: Date, remaining left: Int) -> Int {
        if let restEnd, let window, window.end == restEnd {
            return max(1, Int(restEnd.timeIntervalSince(window.from).rounded()))
        }
        return max(1, left)
    }

    private func observe(now: Date) {
        guard let restEnd else {
            window = nil
            return
        }
        if window?.end == restEnd { return }
        window = restEnd > now ? Window(end: restEnd, from: now) : nil
    }
}
