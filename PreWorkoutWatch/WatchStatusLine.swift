import SwiftUI

/// Foot of the screen: how old the mirrored state is and whether the phone
/// is reachable. This is the single place both facts are stated — the
/// command bar no longer repeats them (design spec §c/§b).
///
/// Freshness is derivable entirely from store-provided signals: the
/// watch-local receipt time (`lastSnapshotReceivedAt`, skew-proof), then the
/// phone's `sentAt` delivery stamp, then the content `updatedAt`. The phone
/// re-sends the application context on phase changes and on
/// re-activation/reachability recovery, so an ageing stamp *is* the signal
/// that nothing happened. A `TimelineView` tick re-evaluates the band every
/// 10 s while the view is on screen; nothing polls WCSession.
///
/// A terminal snapshot (`isEnded`) is not "stale" — it is finished, so the
/// freshness band is suppressed instead of warning about an update that will
/// never come.
struct WatchStatusLine: View {
    var snapshot: WatchSessionSnapshot?
    var isReachable: Bool
    var isActivated: Bool
    /// WCSession activation ended with an error / `notActivated`.
    var activationFailed: Bool = false
    /// Watch-local time the current snapshot was accepted by the store.
    var receivedAt: Date? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            VStack(spacing: 2) {
                if let snapshot, snapshot.isEnded != true {
                    freshness(snapshot: snapshot, now: context.date)
                }
                connection
            }
            .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch.status")
    }

    // MARK: Freshness

    @ViewBuilder
    private func freshness(snapshot: WatchSessionSnapshot, now: Date) -> some View {
        let band = WatchFreshness.of(
            updatedAt: snapshot.updatedAt,
            sentAt: snapshot.sentAt,
            receivedAt: receivedAt,
            restEnd: snapshot.restEnd,
            isReachable: isReachable,
            now: now
        )
        let age = Text("Updated \(WatchFreshness.ago(seconds: band.seconds))")
            .font(.system(.caption2))
            .foregroundStyle(WV.muted)
        switch band {
        case .fresh:
            age
        case .stale:
            // Subtle: the timestamp stays, plus a word and a dot — the
            // band is never colour-only.
            HStack(spacing: 4) {
                Circle()
                    .fill(WV.gold)
                    .frame(width: 5, height: 5)
                Text("Stale")
                    .font(.system(.caption2, weight: .semibold))
                    .foregroundStyle(WV.gold)
                age
            }
        case .old:
            VStack(spacing: 1) {
                Label("iPhone is not sending the session", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.caption2))
                    .foregroundStyle(WV.gold)
                age
            }
        }
    }

    // MARK: Connection

    private var connection: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
            Text(connectionText)
                .font(.system(.caption2))
                .foregroundStyle(WV.muted)
        }
    }

    private var dotColor: Color {
        if activationFailed { return WV.gold }
        if isReachable { return WV.lime }
        return isActivated ? WV.gold : WV.faint
    }

    private var connectionText: LocalizedStringKey {
        if activationFailed { return "Connection problem" }
        if isReachable { return "Connected to iPhone" }
        return isActivated ? "iPhone not reachable" : "Connecting to iPhone…"
    }
}

#Preview {
    VStack(spacing: 12) {
        WatchStatusLine(snapshot: .placeholder, isReachable: true, isActivated: true)
        WatchStatusLine(snapshot: .placeholder, isReachable: false, isActivated: true)
        WatchStatusLine(snapshot: nil, isReachable: false, isActivated: false,
                        activationFailed: true)
    }
}
