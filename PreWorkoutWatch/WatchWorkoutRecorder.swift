import Combine
import Foundation
import HealthKit
import WatchConnectivity

/// Records the workout the phone runs: an `HKWorkoutSession` keeps the watch
/// app awake and measures the heart rate, and on save the workout goes into
/// Apple Health. The phone stays the owner of the workout; this follows its
/// snapshots. Without Health permission nothing is recorded.
@MainActor
final class WatchWorkoutRecorder: NSObject, ObservableObject {
    static let shared = WatchWorkoutRecorder()

    /// Latest heart rate in beats per minute; nil until measured.
    @Published private(set) var heartRate: Int?

    private static let sessionKey = "preworkout.watch.recordedSession"

    private let store = HKHealthStore()
    private var recording: WorkoutRecording?
    private var isStarting = false
    private var latest: WatchSessionSnapshot?

    /// Phone workout id of the running recording; kept for a relaunch.
    private var recordingId: String? {
        get { UserDefaults.standard.string(forKey: Self.sessionKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sessionKey) }
    }

    /// Follows the phone: starts, pauses, resumes and ends the recording.
    func follow(_ snapshot: WatchSessionSnapshot) {
        latest = snapshot
        if snapshot.isEnded == true {
            // An old end must not close a recording of another workout.
            if let recordingId, recordingId == snapshot.sessionId { finish(save: snapshot.isSaved == true) }
            return
        }
        guard let id = snapshot.sessionId else { return }
        if recording != nil, let recordingId, recordingId != id {
            // The end of the previous workout never arrived: keep what was measured.
            finish(save: true)
        }
        guard let recording else {
            start()
            return
        }
        if recordingId != id {
            recordingId = id
            report(.recording, id)
        }
        recording.setPaused(snapshot.isPaused)
    }

    /// Starts the recording. Also used when the phone opens this app for a
    /// workout, before its first snapshot is in.
    func start() {
        guard recording == nil, !isStarting, HKHealthStore.isHealthDataAvailable() else { return }
        isStarting = true
        Task {
            defer { isStarting = false }
            let workout = HKObjectType.workoutType()
            try? await store.requestAuthorization(
                toShare: [workout],
                read: [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)]
            )
            guard store.authorizationStatus(for: workout) == .sharingAuthorized, recording == nil,
                  latest?.isEnded != true || latest?.sessionId != recordingId else { return }
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
            guard let session = try? HKWorkoutSession(healthStore: store, configuration: configuration) else { return }
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
            attach(session, builder)
            recordingId = nil
            await recording?.begin()
            if let latest, latest.isEnded != true { follow(latest) }
        }
    }

    /// Takes over the recording the system kept while the app was not running.
    func recover() {
        guard recording == nil else { return }
        store.recoverActiveWorkoutSession { session, _ in
            guard let session else { return }
            Task { @MainActor in
                let shared = WatchWorkoutRecorder.shared
                guard shared.recording == nil else { return }
                shared.attach(session, session.associatedWorkoutBuilder())
                if let latest = shared.latest { shared.follow(latest) }
            }
        }
    }

    private func attach(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        builder.delegate = self
        recording = WorkoutRecording(session: session, builder: builder)
    }

    private func finish(save: Bool) {
        guard let finished = recording else { return }
        let id = recordingId
        recording = nil
        recordingId = nil
        heartRate = nil
        Task {
            let saved = await finished.end(save: save && id != nil, workoutId: id ?? "")
            if let id { report(saved ? .saved : .none, id) }
        }
    }

    /// Tells the phone, so it does not add the same workout to Health.
    private func report(_ state: WatchHealthReport.State, _ id: String) {
        guard WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo(WatchHealthReport(sessionId: id, state: state).payload)
    }
}

extension WatchWorkoutRecorder: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        let type = HKQuantityType(.heartRate)
        guard collectedTypes.contains(type),
              let value = workoutBuilder.statistics(for: type)?.mostRecentQuantity() else { return }
        let beats = Int(value.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        Task { @MainActor [weak self] in
            guard self?.recording != nil else { return }
            self?.heartRate = beats
        }
    }
}

/// The HealthKit pair of one recording. HealthKit objects are thread-safe.
private final class WorkoutRecording: @unchecked Sendable {
    private let session: HKWorkoutSession
    private let builder: HKLiveWorkoutBuilder

    init(session: HKWorkoutSession, builder: HKLiveWorkoutBuilder) {
        self.session = session
        self.builder = builder
    }

    func begin() async {
        session.startActivity(with: Date())
        try? await builder.beginCollection(at: Date())
    }

    func setPaused(_ paused: Bool) {
        if paused, session.state == .running { session.pause() }
        if !paused, session.state == .paused { session.resume() }
    }

    /// Ends the recording. True when the workout was saved to Health.
    func end(save: Bool, workoutId: String) async -> Bool {
        session.end()
        guard save else {
            builder.discardWorkout()
            return false
        }
        do {
            try await builder.endCollection(at: Date())
            try await builder.addMetadata([
                HKMetadataKeyExternalUUID: workoutId,
                HKMetadataKeyWorkoutBrandName: "PreWorkout",
                HKMetadataKeyIndoorWorkout: true,
            ])
            return try await builder.finishWorkout() != nil
        } catch {
            return false
        }
    }
}
