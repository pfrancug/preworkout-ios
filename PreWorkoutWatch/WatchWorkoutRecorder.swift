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
    private var isRecovering = false
    private var recoveryTried = false
    /// A start asked for while a recording left by an earlier launch was being looked up.
    private var startAfterRecovery = false
    /// When the recording was asked for.
    private var requestedAt = Date.distantPast
    private var latest: WatchSessionSnapshot?
    /// Workout of the last live snapshot.
    private var expectedId: String?
    /// The system ended the recording of this workout (another app took over): not started again.
    private var interruptedId: String?
    /// A recording the phone never named a workout for is dropped after this time.
    private static let orphanTimeout = Duration.seconds(300)

    /// Phone workout id of the running recording; kept for a relaunch.
    private var recordingId: String? {
        get { UserDefaults.standard.string(forKey: Self.sessionKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sessionKey) }
    }

    /// Follows the phone: starts, pauses, resumes and ends the recording.
    func follow(_ snapshot: WatchSessionSnapshot) {
        latest = snapshot
        if snapshot.isEnded != true { expectedId = snapshot.sessionId }
        // A start or recovery under way applies the latest state when it is done.
        guard !isStarting, !isRecovering else { return }
        if snapshot.isEnded == true {
            followEnd(snapshot)
            return
        }
        guard let id = snapshot.sessionId, id != interruptedId else { return }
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

    private func followEnd(_ snapshot: WatchSessionSnapshot) {
        guard recording != nil else {
            expectedId = nil
            // The recording may still run from before a relaunch.
            if recordingId != nil, !recoveryTried { recover() }
            return
        }
        // An old end must not close a recording of another workout.
        if WatchRecordingRule.ends(snapshot, recordingId: recordingId ?? expectedId, since: requestedAt) {
            if recordingId == nil { recordingId = snapshot.sessionId }
            finish(save: snapshot.isSaved == true)
        }
        expectedId = nil
    }

    /// The workout to record is already over.
    private var isOver: Bool {
        guard let latest else { return false }
        return WatchRecordingRule.ends(latest, recordingId: expectedId, since: requestedAt)
    }

    /// Starts the recording. Also used when the phone opens this app for a
    /// workout, before its first snapshot is in.
    func start() {
        guard recording == nil, !isStarting, HKHealthStore.isHealthDataAvailable() else { return }
        requestedAt = Date()
        if !isRecovering, recordingId != nil, !recoveryTried { recover() }
        if isRecovering { startAfterRecovery = true } else { startNow() }
    }

    private func startNow() {
        guard recording == nil, !isStarting else { return }
        isStarting = true
        Task {
            await beginRecording()
            isStarting = false
            // Also an end that came while the permission was being asked for.
            if recording != nil, let latest { follow(latest) }
        }
    }

    private func beginRecording() async {
        let workout = HKObjectType.workoutType()
        try? await store.requestAuthorization(
            toShare: [workout],
            read: [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)]
        )
        guard store.authorizationStatus(for: workout) == .sharingAuthorized, recording == nil, !isOver else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        guard let session = try? HKWorkoutSession(healthStore: store, configuration: configuration) else { return }
        recordingId = nil
        attach(session, configuration)
        await recording?.begin()
    }

    /// Takes over the recording the system kept while the app was not running.
    func recover() {
        guard recording == nil, !isStarting, !isRecovering else { return }
        isRecovering = true
        recoveryTried = true
        store.recoverActiveWorkoutSession { session, _ in
            Task { @MainActor in WatchWorkoutRecorder.shared.recovered(session) }
        }
    }

    private func recovered(_ session: HKWorkoutSession?) {
        isRecovering = false
        let startsNew = startAfterRecovery && !isOver
        startAfterRecovery = false
        if let session {
            attach(session, session.workoutConfiguration)
        } else {
            recordingId = nil
        }
        if let latest { follow(latest) }
        if startsNew { startNow() }
    }

    private func attach(_ session: HKWorkoutSession, _ configuration: HKWorkoutConfiguration) {
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
        builder.delegate = self
        session.delegate = self
        let attached = WorkoutRecording(session: session, builder: builder)
        recording = attached
        Task {
            try? await Task.sleep(for: Self.orphanTimeout)
            if recording === attached, recordingId == nil { finish(save: false) }
        }
    }

    /// The system ended or refused the recording. What was measured is kept, unless it
    /// hardly started: then the phone adds the workout to Health.
    private func interrupted(_ session: ObjectIdentifier) {
        guard let recording, recording.sessionId == session else { return }
        if recordingId == nil { recordingId = expectedId }
        interruptedId = recordingId
        finish(save: recording.age >= 60)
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

extension WatchWorkoutRecorder: HKWorkoutSessionDelegate {
    // Called on a background queue; an end this class asked for has no `recording` any more.

    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState, date: Date
    ) {
        guard toState == .ended else { return }
        let id = ObjectIdentifier(workoutSession)
        Task { @MainActor [weak self] in self?.interrupted(id) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let id = ObjectIdentifier(workoutSession)
        Task { @MainActor [weak self] in self?.interrupted(id) }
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

    var sessionId: ObjectIdentifier { ObjectIdentifier(session) }

    /// Seconds since the recording started; 0 when it never did.
    var age: TimeInterval { session.startDate.map { Date().timeIntervalSince($0) } ?? 0 }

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
        if session.state != .ended { session.end() }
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
