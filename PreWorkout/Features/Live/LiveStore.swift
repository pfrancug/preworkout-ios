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
    /// Exercise lookup in the loaded library, nil while it isn't loaded.
    @ObservationIgnored var exerciseLookup: @MainActor (String) -> Exercise? = { _ in nil }

    enum Keys {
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
    /// Ids of the last watch commands, newest last.
    @ObservationIgnored private var handledWatchCommands: [String] = []
    /// `unload` ran (sign-out): a watch command must not bring the draft back.
    @ObservationIgnored private var unloaded = false
    /// Workout the Live Activity was started for; nil for one left by an earlier launch.
    @ObservationIgnored private var activitySessionId: String?
    /// Exercises from the disk cache, for when the library isn't loaded yet.
    @ObservationIgnored private var cachedExercises: [String: Exercise]?
    /// Ids the disk cache was read again for, without finding them.
    @ObservationIgnored private var missingExercises: Set<String> = []
    /// The session being cleared was saved.
    @ObservationIgnored private var endedSaved = false
    /// Finish command from the watch being saved, and the last one that failed.
    @ObservationIgnored private var watchFinishing = false
    @ObservationIgnored private var failedWatchCommand: String?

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
        watchSessionSender.keepsDraft = { [weak self] id in
            guard let self, !self.unloaded else { return false }
            return LiveStoreStorage.hasDraft(id)
        }
        // An exercise created offline can get another id from the server.
        NotificationCenter.default.addObserver(
            forName: .exerciseIdRemapped, object: nil, queue: .main
        ) { [weak self] note in
            guard let from = note.userInfo?["from"] as? String, let to = note.userInfo?["to"] as? String else { return }
            Task { @MainActor [weak self] in self?.remapExercise(from: from, to: to) }
        }
    }

    private func remapExercise(from old: String, to new: String) {
        cachedExercises = nil
        missingExercises = []
        if session != nil { update { s, _ in s.remapExercise(from: old, to: new) } }
        LiveStoreStorage.writeQueue.async { LiveStoreStorage.remapExercise(from: old, to: new) }
    }

    // MARK: Lifecycle

    /// Loads the session of `person` from local storage only. The live draft
    /// never touches the server; the finished workout syncs at save time.
    func load(person: String) async {
        unloaded = false
        if personId != person {
            personId = person
            session = LiveStoreStorage.read(person)
            // How the previous person's workout ended says nothing about this one.
            endedSaved = false
            afterChange(save: false)
        }
    }

    /// Starts a session, empty or with exercises (e.g. a repeated workout).
    /// `planId` / `planDayId` link the local draft to its plan day; they only
    /// reach the server when the finished workout is explicitly saved.
    /// Returns false when a workout is already running: it is never overwritten.
    @discardableResult
    func start(exercises: [LiveExercise] = [], title: String = "", planId: String? = nil, planDayId: String? = nil) -> Bool {
        guard session == nil, personId != nil else { return false }
        var fresh = LiveSession(date: DayString.today, now: LiveSession.nowMs)
        fresh.exercises = exercises
        fresh.title = title
        fresh.planId = planId
        fresh.planDayId = planDayId
        session = fresh
        endedSaved = false
        afterChange()
        WatchAppLauncher.startRecording()
        Analytics.send("Workout.liveStarted")
        return true
    }

    /// Bumped when a plan-day start should bring the live tab to the front
    /// (the plan screens live in another tab's navigation stack).
    private(set) var presentLiveCount = 0

    /// Starts a live workout seeded from a plan day (local draft only).
    /// Returns false when a workout is already running, so the running
    /// session is never overwritten.
    @discardableResult
    func startFromPlanDay(exercises: [LiveExercise], title: String, planId: String, planDayId: String) -> Bool {
        guard start(exercises: exercises, title: title, planId: planId, planDayId: planDayId) else { return false }
        presentLiveCount += 1
        return true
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
    func clear(saved: Bool = false) {
        endedSaved = saved
        session = nil
        afterChange()
    }

    /// Bumped after a live workout was saved (the workout list reloads).
    private(set) var savedCount = 0

    /// After the workout was saved: once the finish sheet has closed, end the
    /// session and switch to the workout list in the same update.
    func didSave(sessionId: String) {
        Task { @MainActor [weak self] in
            // Let the finish sheet close before the tabs change under it.
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.session?.id == sessionId else { return }
            self.clear(saved: true)
            self.savedCount += 1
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
        unloaded = true
        cachedExercises = nil
        missingExercises = []
        endedSaved = false
        afterChange(save: false)
    }

    static func deleteAllLocalSessions() {
        LiveStoreStorage.deleteAll()
    }

    // MARK: Feedback

    func tap() {
        if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    func success() {
        if haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func signal() {
        // In the background the scheduled notification does this.
        guard UIApplication.shared.applicationState != .background else { return }
        if haptics { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        if sound { AudioServicesPlaySystemSound(1005) }
    }

    // MARK: Side effects

    private func afterChange(save: Bool = true) {
        if save, let personId {
            // Encode + write on the serial background queue (S7), with the
            // snapshot taken now so later changes cannot leak into this write.
            let snapshot = session
            LiveStoreStorage.writeQueue.async { LiveStoreStorage.write(snapshot, person: personId) }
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
    /// session (finished/discarded) sends the sender's terminal
    /// `isEnded` snapshot so the watch stops presenting a live session.
    /// A live session with no exercise yet sends its id and title only.
    private func sendWatchSnapshot() {
        guard let session else {
            watchSessionSender.send(nil, saved: endedSaved)
            return
        }
        guard let index = session.shownExerciseIndex else {
            let title = session.title.trimmingCharacters(in: .whitespaces)
            var snapshot = PhoneWatchSessionSnapshot.empty(
                from: session, name: title.isEmpty ? String(localized: "Workout") : title, nowMs: LiveSession.nowMs
            )
            snapshot.lastCommandId = handledWatchCommands.last
            snapshot.failedCommandId = failedWatchCommand
            watchSessionSender.send(snapshot)
            return
        }
        let shown = session.exercises[index]
        var snapshot = PhoneWatchSessionSnapshot.make(
            from: session,
            shown: shown,
            exerciseName: name(of: shown),
            nowMs: LiveSession.nowMs
        )
        snapshot.lastCommandId = handledWatchCommands.last
        snapshot.failedCommandId = failedWatchCommand
        snapshot.needsTimerStart = shown.item.sequence.count <= 1 && !shown.item.isSession
            && !(snapshot.isSetTimerRunning ?? false) && watchTimerField(shown) != nil
            && timerMode(for: shown.item.exerciseId) != .manual
        watchSessionSender.send(snapshot)
    }

    /// Applies a watch command (`LiveSession.apply`). The command id goes back
    /// in the next snapshot even when nothing changed, so the watch knows the
    /// phone has seen it; a repeated delivery is ignored.
    private func applyWatchCommand(_ request: WatchCommandRequest) {
        if let id = request.id {
            guard !handledWatchCommands.contains(id) else { return }
            handledWatchCommands = handledWatchCommands.suffix(19) + [id]
        }
        restoreForWatchCommand()
        guard session != nil else {
            watchSessionSender.send(nil)
            return
        }
        switch request.command {
        case .startTimer: startTimerFromWatch(request)
        case .finishWorkout: finishFromWatch(request)
        default: update { s, t in s.apply(request, t) }
        }
    }

    private func watchTimerField(_ exercise: LiveExercise) -> LiveSession.TimerField? {
        let measurement = cachedExercise(exercise.countedExerciseId)?.measurement ?? "reps"
        return LiveWorkoutLogic.timerField(measurement: measurement)
    }

    /// Starts the timer of the current set, as the button on the phone does.
    func startTimedSet(_ e: LiveExercise, field: LiveSession.TimerField?) {
        if timerMode(for: e.item.exerciseId) == .countdown {
            requestNotificationsIfNeeded()
            let target = countdownPrefill(for: e, field: field ?? .hold)
            setCountdownTarget(target, for: e.item.exerciseId)
            update { s, t in s.startSetTimer(t, target: target, countsDown: true, field: field) }
        } else {
            let target = field == .hold ? LiveWorkoutLogic.holdTarget(e) : nil
            update { s, t in s.startSetTimer(t, target: target, countsDown: false, field: field) }
        }
    }

    private func startTimerFromWatch(_ request: WatchCommandRequest) {
        guard let session, !session.isPaused, session.rest == nil, session.setTimer == nil,
              let index = session.shownIndex(matching: request),
              !session.exercises[index].item.isSession, !session.exercises[index].isComplete,
              let field = watchTimerField(session.exercises[index]) else {
            // Stale tap: the watch gets the current state back.
            sendWatchSnapshot()
            return
        }
        update { s, _ in s.goTo(index) }
        startTimedSet(session.exercises[index], field: field)
    }

    /// Saves the workout from the watch: the set in progress counts, unfinished
    /// exercises are skipped. On failure the workout stays on the phone as it was.
    private func finishFromWatch(_ request: WatchCommandRequest) {
        guard let session, let personId, !watchFinishing else { return }
        let now = LiveSession.nowMs
        var closed = session
        let timed = closed.setTimerExercise ?? closed.currentExercise
        closed.commitInProgressForFinish(now, fallbackField: timed.flatMap { watchTimerField($0) })
        closed.skipIncomplete()
        closed.durationMin = nil
        guard closed.loggedSetCount > 0 else {
            failedWatchCommand = request.id
            sendWatchSnapshot()
            return
        }
        watchFinishing = true
        let input = closed.workoutInput(now)
        let background = UIApplication.shared.beginBackgroundTask(withName: "watch-finish")
        Task {
            defer {
                watchFinishing = false
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                _ = try await APIClient.shared.createWorkout(input, person: personId)
                Analytics.send("Workout.liveFinished", [
                    "exerciseCount": Analytics.exerciseCountBucket(input.exercises.count),
                    "duration": Analytics.durationBucket(seconds: Double(input.durationMin ?? 0) * 60),
                    "source": "watch",
                ])
                guard self.session?.id == closed.id else { return }
                clear(saved: true)
                savedCount += 1
            } catch {
                failedWatchCommand = request.id
                sendWatchSnapshot()
            }
        }
    }

    /// A watch command can launch the app in the background, where no screen
    /// loads the draft. Not after a sign-out in this process.
    private func restoreForWatchCommand() {
        guard personId == nil, !unloaded,
              let person = UserDefaults.standard.string(forKey: "preworkout.activePersonId"), !person.isEmpty,
              let draft = LiveStoreStorage.read(person) else { return }
        // Without a draft nothing is set, so `load` still reads the file later.
        personId = person
        session = draft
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
        // More than a moment late = back from the background, where the
        // notification already fired: don't play the signal a second time.
        if let r = s.rest, !r.alerted, r.remaining(now) <= 0 {
            if r.remaining(now) > -1.5 { signal() }
            update { s, _ in s.rest?.alerted = true }
        }
        if let t = s.setTimer, t.shouldAlert(now) {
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
        requestNotificationsIfNeeded()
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

    /// Schedules again what was refused while the permission was undecided.
    func rescheduleNotifications() {
        scheduledRest = nil
        scheduledSetTimer = nil
        scheduleRestNotification()
        scheduleSetTimerNotification()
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
            ? e.item.sequence.map { resolvedName($0) }.joined(separator: " → ")
            : resolvedName(e.item.exerciseId)
    }

    /// `exerciseName` returns the id itself until the library is loaded (right
    /// after launch, or never when a watch command launched the app).
    private func resolvedName(_ id: String) -> String {
        let name = exerciseName(id)
        guard name == id else { return name }
        return cachedExercise(id)?.name ?? id
    }

    private func cachedExercise(_ id: String) -> Exercise? {
        if let exercise = exerciseLookup(id) ?? cachedExercises?[id] { return exercise }
        // Read again once per unknown id: it may have been created since the last read.
        guard cachedExercises == nil || missingExercises.insert(id).inserted else { return nil }
        let cached: [Exercise] = DiskCache.read("exercises") ?? []
        cachedExercises = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return cachedExercises?[id]
    }

    // MARK: Live Activity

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
            await endActivities()
            return
        }
        // The title is fixed per activity, so another workout needs a new one.
        if let owner = activitySessionId, owner != s.id { await endActivities() }
        activitySessionId = s.id
        let state = LiveActivityContentBuilder.content(s, activityName: {
            LiveActivityContentBuilder.shortened(name(of: $0))
        })
        guard state != lastContent else { return }
        // The user swiped it away: leave it closed for this workout.
        if activity?.activityState == .dismissed { return }
        lastContent = state
        if let current = activity, current.activityState == .active || current.activityState == .stale {
            // Activity.update is @concurrent in the iOS 27 SDK, so the compiler
            // won't take a main-actor handle directly. This handle is only used
            // to update our own Live Activity.
            nonisolated(unsafe) let current = current
            await current.update(ActivityContent(state: state, staleDate: nil))
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastContent = nil
            return
        }
        let title = s.title.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Workout") : s.title
        activity = try? Activity.request(
            attributes: WorkoutActivityAttributes(title: title),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
        // Refused (the app is in the background): try again on the next change.
        if activity == nil { lastContent = nil }
    }

    private func endActivities() async {
        lastContent = nil
        activity = nil
        activitySessionId = nil
        for a in Activity<WorkoutActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }
}
