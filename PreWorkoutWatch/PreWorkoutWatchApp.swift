import HealthKit
import SwiftUI
import WatchKit

@main
struct PreWorkoutWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchAppDelegate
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
    @ObservedObject private var recorder = WatchWorkoutRecorder.shared
    @Environment(\.scenePhase) private var scenePhase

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
            heartRate: recorder.heartRate,
            finishRefused: store.finishRefused,
            receivedAt: store.lastSnapshotReceivedAt,
            onPauseResume: { store.sendPauseResumeCommand() },
            onCompleteSet: { store.sendSetCommand(.completeSet) },
            onSkipRest: { store.sendSetCommand(.skipRest) },
            onStartTimer: { store.sendSetCommand(.startTimer) },
            onFinishWorkout: { store.sendFinishCommand() },
            onRestTick: {
                store.evaluateRestHaptic()
                store.evaluatePendingTimeout()
            }
        )
        // A recording can only start while the app is on screen.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.followPhone() }
        }
    }
}

/// The system opens the app here when the phone starts a workout, or after it
/// stopped the app during a recording.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        WatchWorkoutRecorder.shared.start()
    }

    func handleActiveWorkoutRecovery() {
        WatchWorkoutRecorder.shared.recover()
    }
}
