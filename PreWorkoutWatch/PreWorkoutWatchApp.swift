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
            commandFailed: store.commandFailed,
            onPauseResume: { store.sendPauseResumeCommand() },
            onRestTick: {
                store.evaluateRestHaptic()
                store.evaluatePendingTimeout()
            }
        )
    }
}
