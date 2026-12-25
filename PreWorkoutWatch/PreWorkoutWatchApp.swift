import SwiftUI

@main
struct PreWorkoutWatchApp: App {
    @StateObject private var sessionStore = WatchSessionStore()

    var body: some Scene {
        WindowGroup {
            WatchSessionRoot(store: sessionStore)
        }
    }
}

/// Feeds the observable store into the pure root view.
private struct WatchSessionRoot: View {
    @ObservedObject var store: WatchSessionStore

    var body: some View {
        WatchRootView(
            snapshot: store.snapshot,
            isReachable: store.isReachable,
            isActivated: store.isActivated,
            isRestOver: store.isRestOver,
            isCommandPending: store.pendingCommand != nil,
            isSetCommandPending: store.isSetCommandPending,
            commandFailed: store.commandFailed,
            activationFailed: store.activationFailed,
            receivedAt: store.lastSnapshotReceivedAt,
            onPauseResume: { store.sendPauseResumeCommand() },
            onCompleteSet: { store.sendSetCommand(.completeSet) },
            onSkipRest: { store.sendSetCommand(.skipRest) },
            onRestTick: {
                store.evaluateRestHaptic()
                store.evaluatePendingTimeout()
            }
        )
    }
}
