import Foundation
import WatchConnectivity

/// WCSession stub for the phone-mirrored live session (watchOS plan,
/// option A): activates the session and keeps the last snapshot received
/// via `updateApplicationContext` (reachability included). Sending
/// snapshots from the phone and watch->phone commands (start/pause,
/// complete set) are later milestones — nothing is synced yet, and the
/// phone remains the only owner of session state.
@MainActor
final class WatchSessionStore: NSObject, ObservableObject {
    @Published private(set) var snapshot: WatchSessionSnapshot?
    @Published private(set) var isActivated = false
    @Published private(set) var isReachable = false

    override init() {
        super.init()
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }
}

extension WatchSessionStore: WCSessionDelegate {
    // WCSessionDelegate is not main-actor isolated and callbacks arrive on a
    // background queue: decode there, then hop to the main actor with only
    // Sendable values (same pattern as LiveStore callbacks on the phone).

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isActivated = activationState == .activated
            self?.isReachable = reachable
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isReachable = reachable
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        guard let snapshot = WatchSessionSnapshot.decode(applicationContext: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.snapshot = snapshot
        }
    }
}
