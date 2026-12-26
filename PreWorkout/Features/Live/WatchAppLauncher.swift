import HealthKit
import WatchConnectivity

/// Opens the watch app when a workout starts on the phone, so it can record
/// heart rate without the user looking for it.
@MainActor
enum WatchAppLauncher {
    static func startRecording() {
        guard WCSession.isSupported(), HKHealthStore.isHealthDataAvailable() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        Task {
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
            // Without the watch nearby nothing happens; the workout runs anyway.
            try? await HKHealthStore().startWatchApp(toHandle: configuration)
        }
    }
}
