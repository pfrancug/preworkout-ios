import ActivityKit
import AudioToolbox
import Foundation
import Observation
import UIKit
import UserNotifications

/// The running live workout of the active person. Kept in a JSON file on the
/// phone (written on every change, so killing the app never loses a set), like
/// the web app keeps it in localStorage. The draft is local-only: it is never
/// synced to the server — only the finished workout is saved (through the
/// outbox, like any workout).
@MainActor
@Observable
final class LiveStore {
    private(set) var session: LiveSession?
    private(set) var personId: String?
    /// The live tab is on screen.
    var presented = false
    /// The scene is in the foreground. The idle timer is only disabled then.
    private var appActive = true { didSet { updateIdleTimer() } }

    var defaultRest: Int {
        didSet { UserDefaults.standard.set(defaultRest, forKey: Keys.defaultRest) }
    }
    var haptics: Bool {
        didSet { UserDefaults.standard.set(haptics, forKey: Keys.haptics) }
    }
    var sound: Bool {
        didSet { UserDefaults.standard.set(sound, forKey: Keys.sound) }
    }
    var defaultTimerMode: TimedSetMode {
        didSet { UserDefaults.standard.set(defaultTimerMode.rawValue, forKey: Keys.defaultTimerMode) }
    }

    /// Exercise name lookup (set by the app from the exercise library).
    @ObservationIgnored var exerciseName: @MainActor (String) -> String = { $0 }

    private enum Keys {
        static let defaultRest = "preworkout.live.defaultRest"
        static let haptics = "preworkout.live.haptics"
        static let sound = "preworkout.live.sound"
        static let defaultTimerMode = "preworkout.live.timerMode.default"
        static let timerMode = "preworkout.live.timerMode."
        static let countdownTarget = "preworkout.live.countdownTarget."
        static let askedNotifications = "preworkout.live.askedNotifications"
    }

    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var scheduledRest: String?
    @ObservationIgnored private var scheduledSetTimer: String?
    @ObservationIgnored private let notificationSilencer = ForegroundNotificationSilencer()
    @ObservationIgnored private var activity: Activity<WorkoutActivityAttributes>?
    @ObservationIgnored private var lastContent: WorkoutActivityAttributes.ContentState?
    /// Serializes Live Activity updates (N11): each new update task first
    /// awaits the previous one, so an older state can never land after a newer.
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    /// Phone -> watch live-session mirror (N3 milestone 3): fed only from
    /// `afterChange`, sends only on snapshot-content changes; guarded
    /// activation (no-op in previews/tests, unsupported, or unpaired).
    @ObservationIgnored private let watchSessionSender = WatchSessionSender()
    /// Serial background queue for session persistence (S7): writes run in
    /// submission order off the main actor, so a newer snapshot is never
    /// overtaken by an older one. `deleteAllLocalSessions` waits on it too.
    private static let writeQueue = DispatchQueue(label: "preworkout.live.write")

    init() {
        let d = UserDefaults.standard
        defaultRest = d.object(forKey: Keys.defaultRest) as? Int ?? LiveSession.defaultRestSeconds
        haptics = d.object(forKey: Keys.haptics) as? Bool ?? true
        sound = d.object(forKey: Keys.sound) as? Bool ?? true
        if let raw = d.string(forKey: Keys.defaultTimerMode), let mode = TimedSetMode(rawValue: raw) {
            defaultTimerMode = mode
        } else {
            defaultTimerMode = .stopwatch
        }
        activity = Activity<WorkoutActivityAttributes>.activities.first
        UNUserNotificationCenter.current().delegate = notificationSilencer
        // Watch commands (milestones 4-5) enter through the same
        // `update` path as the on-phone buttons (see `applyWatchCommand`).
        watchSessionSender.onWatchCommand = { [weak self] request in
            self?.applyWatchCommand(request)
        }
    }

    // MARK: Timer mode

    func timerMode(for exerciseId: String) -> TimedSetMode {
        if let raw = UserDefaults.standard.string(forKey: Keys.timerMode + exerciseId),
           let mode = TimedSetMode(rawValue: raw) {
            return mode
        }
        return defaultTimerMode
    }

    func setTimerMode(_ mode: TimedSetMode, for exerciseId: String) {
        UserDefaults.standard.set(mode.rawValue, forKey: Keys.timerMode + exerciseId)
        if mode == .countdown { prepareCountdownNotifications() }
    }

    func savedCountdownTarget(for exerciseId: String) -> Double? {
        guard UserDefaults.standard.object(forKey: Keys.countdownTarget + exerciseId) != nil else { return nil }
        let value = UserDefaults.standard.double(forKey: Keys.countdownTarget + exerciseId)
        guard Limits.durationSeconds.contains(value), value >= 1 else { return nil }
        return value
    }

    func setCountdownTarget(_ seconds: Double, for exerciseId: String) {
        UserDefaults.standard.set(Limits.durationSeconds.clamp(max(1, seconds)), forKey: Keys.countdownTarget + exerciseId)
    }

    /// Remembered goal first, then the previous set, plan hold target, pending value, seed.
    func countdownPrefill(for e: LiveExercise, field: LiveSession.TimerField) -> Double {
        if let saved = savedCountdownTarget(for: e.item.exerciseId) { return saved }
        if let last = e.item.sets.last {
            if field == .hold, let value = last.holdSeconds, value >= 1 {
                return Limits.durationSeconds.clamp(value)
            }
            if field == .duration, let value = last.durationSeconds, value >= 1 {
                return Limits.durationSeconds.clamp(Double(value))
            }
        }
        if field == .hold, let target = e.target?["targetHoldMax"] ?? e.target?["targetHoldMin"], target >= 1 {
            return Limits.durationSeconds.clamp(target)
        }
        if field == .hold, let pending = e.pending.holdSeconds, pending >= 1 {
            return Limits.durationSeconds.clamp(pending)
        }
        if field == .duration, let pending = e.pending.durationSeconds, pending >= 1 {
            return Limits.durationSeconds.clamp(Double(pending))
        }
        return field == .hold ? SetField.hold.seed : SetField.duration.seed
    }

    /// Prompt once, the first time the user picks or starts a countdown.
    /// Denial is fine: in-app sound still plays in the foreground.
    func prepareCountdownNotifications() {
        guard UserDefaults.standard.object(forKey: Keys.askedNotifications) == nil else { return }
        UserDefaults.standard.set(true, forKey: Keys.askedNotifications)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Lifecycle

    /// Loads the session of `person` from local storage only. The live draft
    /// never touches the server; the finished workout syncs at save time.
    func load(person: String) async {
        if personId != person {
            personId = person
            session = Self.read(person)
            afterChange(save: false)
        }
    }

    /// Starts a session, empty or with exercises (e.g. a repeated workout).
    /// `planId` / `planDayId` link the local draft to its plan day; they only
    /// reach the server when the finished workout is explicitly saved.
    func start(exercises: [LiveExercise] = [], title: String = "", planId: String? = nil, planDayId: String? = nil) {
        guard personId != nil else { return }
        var fresh = LiveSession(date: DayString.today, now: LiveSession.nowMs)
        fresh.exercises = exercises
        fresh.title = title
        fresh.planId = planId
        fresh.planDayId = planDayId
        session = fresh
        afterChange()
        Analytics.send("Workout.liveStarted")
    }

    /// Bumped when a plan-day start should bring the live tab to the front
    /// (the plan screens live in another tab's navigation stack).
    private(set) var presentLiveCount = 0

    /// Starts a live workout seeded from a plan day (local draft only).
    /// Returns false when a workout is already running, so the running
    /// session is never overwritten.
    @discardableResult
    func startFromPlanDay(exercises: [LiveExercise], title: String, planId: String, planDayId: String) -> Bool {
        guard session == nil, personId != nil else { return false }
        start(exercises: exercises, title: title, planId: planId, planDayId: planDayId)
        presentLiveCount += 1
        return session != nil
    }

    /// Applies a change with the current time and persists it.
    func update(_ change: (inout LiveSession, Double) -> Void) {
        guard var s = session else { return }
        change(&s, LiveSession.nowMs)
        session = s
        afterChange()
    }

    /// Discards an unfinished session (including one restored after the app was killed).
    func discard() {
        if let session {
            let completedExercises = session.exercises.filter { !$0.item.sets.isEmpty }.count
            Analytics.send("Workout.liveAbandoned", [
                "exerciseCount": Analytics.exerciseCountBucket(completedExercises),
                "setCount": Analytics.countBucket(session.loggedSetCount),
                "duration": Analytics.durationBucket(seconds: session.elapsedMs(LiveSession.nowMs) / 1000),
            ])
        }
        clear()
    }

    /// Ends the session (after saving or discarding): removes the local copy.
    /// There is no server draft to clean up — the draft never left the phone.
    func clear() {
        session = nil
        afterChange()
    }

    /// Bumped after a live workout was saved (the workout list reloads).
    private(set) var savedCount = 0

    /// After the workout was saved: switch to the workout list first, then
    /// end the session once the live tab is off screen, so the finish screen
    /// is never re-rendered (or its fields written) without a session.
    func didSave(sessionId: String) {
        savedCount += 1
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.session?.id == sessionId else { return }
            self.clear()
        }
    }

    func restore(_ snapshot: LiveSession) {
        session = snapshot
        afterChange()
    }

    func setAppActive(_ active: Bool) {
        appActive = active
    }

    func refreshIdleTimer() {
        updateIdleTimer()
    }

    func unload() {
        personId = nil
        session = nil
        presented = false
        afterChange(save: false)
    }

    static func deleteAllLocalSessions() {
        // Wait for queued background writes first, then remove: a pending
        // save must not recreate the directory after account deletion.
        Self.writeQueue.sync {
            guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("live", isDirectory: true))
        }
    }

    // MARK: Feedback

    func tap() {
        if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    func success() {
        if haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func signal() {
        if haptics { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        if sound { AudioServicesPlaySystemSound(1005) }
    }

    // MARK: Side effects

    private func afterChange(save: Bool = true) {
        if save, let personId {
            // Encode + write on the serial background queue (S7), with the
            // snapshot taken now so later changes cannot leak into this write.
            let snapshot = session
            Self.writeQueue.async { Self.write(snapshot, person: personId) }
        }
        updateTicker()
        updateIdleTimer()
        scheduleRestNotification()
        scheduleSetTimerNotification()
        updateActivity()
        sendWatchSnapshot()
    }

    /// Mirrors the current session to the watch (N3 milestone 3). Called
    /// only from `afterChange` — i.e. on start, set/rest changes, and
    /// pause/resume via `update` — never from a background loop. A nil
    /// session (finished/discarded) sends nothing extra: the watch
    /// contract has no phase field, so the watch keeps the last
    /// snapshot and shows its `updatedAt` staleness.
    private func sendWatchSnapshot() {
        guard let session,
              let shown = session.setTimerExercise ?? session.currentExercise else {
            watchSessionSender.send(nil)
            return
        }
        let snapshot = PhoneWatchSessionSnapshot.make(
            from: session,
            shown: shown,
            exerciseName: name(of: shown),
            nowMs: LiveSession.nowMs
        )
        watchSessionSender.send(snapshot)
    }

    /// Applies a watch command (N3 milestones 4-5) through the same
    /// public `update` actions — and the same `pause`/`resume`/`logSet`
    /// mutations — as the on-phone buttons, so save, `afterChange`,
    /// Live Activity, outbox-adjacent and watch-snapshot semantics stay
    /// single-sourced in this store. No session (or already in the
    /// requested state) is a no-op via `update`'s nil guard and the
    /// mutations' own guards; unknown commands never reach here
    /// (`WatchCommand.parse` filters them).
    ///
    /// `completeSet` mirrors the phone Finish-set orb exactly: it is
    /// only offered in the `.active` stage (`LiveWorkoutLogic.stage`,
    /// which excludes a running rest and a completed exercise) and
    /// never while paused (the phone's paused overlay covers the
    /// dock), so both are required here. Session-type exercises are
    /// excluded exactly as the phone dock routes them: the dock sends
    /// `session.currentExercise?.item.isSession == true` to
    /// `sessionDock`/`finishSession` (`LiveWorkoutView.swift:753-756`)
    /// and only the non-session branch reaches `activeDock`, so a
    /// watch complete-set for a session exercise is ignored here.
    /// The tapped snapshot set
    /// number (`setIndex`, the 1-based `currentSet` at tap time) must
    /// still be the shown set — `setTimerExercise ?? currentExercise`,
    /// the same exercise `sendWatchSnapshot` mirrors — and that shown
    /// exercise must be the current one `logSet` logs; otherwise the
    /// command is stale/duplicate and ignored (idempotent). Values
    /// always come from the phone pending set via `s.logSet(t)`; the
    /// watch edits no numbers.
    private func applyWatchCommand(_ request: WatchCommandRequest) {
        switch request.command {
        case .pause:
            update { s, t in if !s.isPaused { s.pause(t) } }
        case .resume:
            update { s, t in if s.isPaused { s.resume(t) } }
        case .completeSet:
            guard let setIndex = request.setIndex else { return }
            update { s, t in
                guard !s.isPaused,
                      LiveWorkoutLogic.stage(s) == .active,
                      s.currentExercise?.item.isSession != true,
                      let shown = s.setTimerExercise ?? s.currentExercise,
                      s.currentExercise?.id == shown.id,
                      shown.item.sets.count + 1 == setIndex
                else { return }
                s.logSet(t)
            }
        }
    }

    private func updateIdleTimer() {
        let keepOn = AppSettings.bool(forKey: AppSettings.keepScreenOnKey, default: true)
        UIApplication.shared.isIdleTimerDisabled = keepOn && appActive && session != nil
    }

    /// Fires the end-of-rest / set-timer-target signal once while the app is open.
    private func updateTicker() {
        if session == nil {
            ticker?.cancel()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let s = session, !s.isPaused else { return }
        let now = LiveSession.nowMs
        if let r = s.rest, !r.alerted, r.remaining(now) <= 0 {
            signal()
            update { s, _ in s.rest?.alerted = true }
        }
        if let t = s.setTimer, t.shouldAlert(now) {
            // If we returned after the background notification already fired,
            // don't play the in-app signal a second time.
            let late = t.elapsed(now) - (t.targetSec ?? 0) >= 1.5
            if !late { signal() }
            update { s, _ in s.setTimer?.alerted = true }
        }
    }

    /// Local notification at the end of the rest (shown when the app is in the background).
    private func scheduleRestNotification() {
        let center = UNUserNotificationCenter.current()
        let now = LiveSession.nowMs
        guard let s = session, let r = s.rest, !s.isPaused, !r.alerted, r.remaining(now) > 1 else {
            if scheduledRest != nil {
                center.removePendingNotificationRequests(withIdentifiers: [PhaseNotification.restId])
                scheduledRest = nil
            }
            return
        }
        let key = "\(r.itemId)-\(r.setIndex)-\(r.startedAt)-\(r.durationSec)"
        guard key != scheduledRest else { return }
        scheduledRest = key
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Rest is over")
        if let e = s.currentExercise {
            content.body = String(localized: "Time for your set: \(name(of: e))")
        }
        content.sound = sound ? .default : nil
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: r.remaining(now), repeats: false)
        center.removePendingNotificationRequests(withIdentifiers: [PhaseNotification.restId])
        center.add(UNNotificationRequest(identifier: PhaseNotification.restId, content: content, trigger: trigger))
    }

    /// Local notification at the absolute end of a set countdown (lock screen / background).
    private func scheduleSetTimerNotification() {
        guard let s = session, let t = s.setTimer, t.countsDown, !s.isPaused, !t.alerted,
              let end = t.endDate(), end.timeIntervalSinceNow > 1 else {
            if scheduledSetTimer != nil {
                PhaseNotification.cancel(id: PhaseNotification.setTimerId)
                scheduledSetTimer = nil
            }
            return
        }
        let key = "\(t.startedAt)-\(t.targetSec ?? 0)-\(end.timeIntervalSince1970)"
        guard key != scheduledSetTimer else { return }
        scheduledSetTimer = key
        let body: String
        if let e = s.setTimerExercise ?? s.currentExercise {
            body = String(localized: "\(name(of: e)). Keep going or stop the set.")
        } else {
            body = String(localized: "Keep going or stop the set.")
        }
        PhaseNotification.schedule(
            id: PhaseNotification.setTimerId,
            at: end,
            title: String(localized: "Time's up"),
            body: body,
            sound: sound
        )
    }

    func name(of e: LiveExercise) -> String {
        e.item.sequence.count > 1
            ? e.item.sequence.map(exerciseName).joined(separator: " → ")
            : exerciseName(e.item.exerciseId)
    }

    /// Name for the Live Activity: shortened only at exercise/word boundaries
    /// (never mid-word), with an ellipsis when whole steps no longer fit.
    private func activityName(of e: LiveExercise) -> String {
        let full = name(of: e)
        let limit = 48
        guard full.count > limit else { return full }
        var result = ""
        for step in full.components(separatedBy: " → ") {
            let next = result.isEmpty ? step : result + " → " + step
            if next.count <= limit { result = next } else { break }
        }
        if result.isEmpty {
            for word in full.split(separator: " ", omittingEmptySubsequences: true) {
                let next = result.isEmpty ? String(word) : result + " " + word
                if next.count <= limit { result = next } else { break }
            }
        }
        guard !result.isEmpty, result.count < full.count else { return full }
        return result + "…"
    }

    // MARK: Live Activity

    private func content(_ s: LiveSession) -> WorkoutActivityAttributes.ContentState {
        let now = LiveSession.nowMs
        let date = { (ms: Double) in Date(timeIntervalSince1970: ms / 1000) }
        var restEnd: Date?
        var restPaused: Int?
        if let r = s.rest {
            if let p = r.pausedRemaining { restPaused = p.safeSeconds }
            else { restEnd = date(r.startedAt + r.durationSec * 1000) }
        }
        var exercise = String(localized: "No exercises")
        var detail = ""
        let shown = s.setTimerExercise ?? s.currentExercise
        if let e = shown {
            exercise = activityName(of: e)
            if e.item.isSession {
                detail = String(localized: "Session")
            } else {
                let n = e.item.sets.count + 1
                let total = max(e.plannedSets, n)
                detail = String(localized: "Set \(n) of \(total)")
            }
        }
        var setStopwatchStart: Date?
        var setCountdownEnd: Date?
        var setOvertimeStart: Date?
        var setPausedSeconds: Int?
        if let t = s.setTimer {
            if s.isPaused || t.pausedElapsed != nil {
                setPausedSeconds = t.displaySeconds(now).safeInt
            } else if t.countsDown, let end = t.endDate() {
                if t.isOvertime(now) {
                    setOvertimeStart = end
                } else {
                    setCountdownEnd = end
                }
            } else {
                setStopwatchStart = date(t.startedAt)
            }
        }
        return .init(
            clockStart: date(s.startedAt + s.pausedMs),
            pausedElapsed: s.isPaused ? (s.elapsedMs(now) / 1000).safeInt : nil,
            restEnd: restEnd,
            restPausedRemaining: restPaused,
            exercise: exercise,
            detail: detail,
            setStopwatchStart: setStopwatchStart,
            setCountdownEnd: setCountdownEnd,
            setOvertimeStart: setOvertimeStart,
            setPausedSeconds: setPausedSeconds
        )
    }

    private func updateActivity() {
        // Chain onto the previous update (N11): tasks used to run freely and
        // could interleave at the awaited Activity.update, letting an older
        // state land after a newer one. Now each applyActivity runs to
        // completion before the next starts, and reads the latest session
        // when it runs (the lastContent guard then drops duplicates).
        let previous = activityTask
        activityTask = Task { [weak self] in
            await previous?.value
            await self?.applyActivity()
        }
    }

    /// Ends or updates the Live Activity without sending the main-actor
    /// stored handle into Activity.update, which is @concurrent in the iOS 27 SDK.
    private func applyActivity() async {
        guard let s = session else {
            lastContent = nil
            activity = nil
            for a in Activity<WorkoutActivityAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            return
        }
        let state = content(s)
        guard state != lastContent else { return }
        lastContent = state
        if let current = activity, current.activityState == .active || current.activityState == .stale {
            // Activity.update is @concurrent in the iOS 27 SDK, so the compiler
            // won't take a main-actor handle directly. This handle is only used
            // to update our own Live Activity.
            nonisolated(unsafe) let current = current
            await current.update(ActivityContent(state: state, staleDate: nil))
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let title = s.title.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Workout") : s.title
        activity = try? Activity.request(
            attributes: WorkoutActivityAttributes(title: title),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
    }

    // MARK: Storage

    // Storage runs on the background write queue (see afterChange), so these
    // helpers are nonisolated: they touch only FileManager and local
    // encoder/decoder instances, never actor-isolated state.
    nonisolated private static func url(_ person: String) -> URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let folder = dir.appendingPathComponent("live", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = person.replacingOccurrences(of: "/", with: "_")
        return folder.appendingPathComponent("\(safe).json")
    }

    nonisolated private static func read(_ person: String) -> LiveSession? {
        guard let url = url(person), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LiveSession.self, from: data)
    }

    nonisolated private static func write(_ session: LiveSession?, person: String) {
        guard let url = url(person) else { return }
        if let session, let data = try? JSONEncoder().encode(session) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
