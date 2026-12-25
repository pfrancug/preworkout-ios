import SwiftUI

/// Summary after "Finish workout": time, sets, volume, best sets; title, RPE
/// and notes; saves the session as a normal workout (`POST /workouts`).
struct LiveFinishView: View {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    /// Set once the server has the workout: the screen is on its way out.
    @State private var done = false
    @State private var error: String?
    /// Workout time in minutes, prefilled with the measured one.
    @State private var minutes: Int?
    @AppStorage(AppSettings.batterySaverKey) private var batterySaver = true
    @ScaledMetric(relativeTo: .largeTitle) private var finishIconSize: CGFloat = 40

    var body: some View {
        if let session = live.session {
            form(session)
        } else {
            ProgressView()
        }
    }

    private func form(_ session: LiveSession) -> some View {
        let stats = Stats(session)
        let summary = Form {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: finishIconSize, weight: .heavy))
                        .foregroundStyle(.black)
                        .frame(width: 96, height: 96)
                        .background(LiveMood.done.cta, in: Circle())
                        .shadow(color: LV.lime.opacity(0.6), radius: 36)
                        .padding(.top, 36)
                        .padding(.bottom, 12)
                    Text("Great job")
                        .font(.system(.title, weight: .heavy))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.7)
                        .lineLimit(2)
                    Text(verbatim: DayString.dayLong(session.date))
                        .foregroundStyle(LV.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            }

            Section {
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        StatTile(value: Clock.elapsed(shownMs(session))) { Text("common.time") }
                        StatTile(value: "\(stats.exercises)") { Text("Exercises") }
                    }
                    GridRow {
                        StatTile(value: "\(stats.sets)") { Text("Sets") }
                        if stats.volume > 0 {
                            StatTile(value: stats.volume.short(0)) { Text("Volume kg") }
                        } else {
                            StatTile(value: "\(stats.reps)") { Text("Reps") }
                        }
                    }
                    if stats.hold > 0 {
                        GridRow {
                            StatTile(value: Clock.text(stats.hold)) { Text("Hold time") }
                                .gridCellColumns(2)
                        }
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if !stats.highlights.isEmpty {
                Section("Best of this workout") {
                    ForEach(stats.highlights) { h in
                        HStack {
                            Image(systemName: h.icon).foregroundStyle(LV.gold).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.label).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: live.name(of: h.exercise))
                            }
                            Spacer()
                            Text(verbatim: h.value).font(.headline).monospacedDigit()
                        }
                    }
                }
            }

            Section {
                IntField("Duration", value: $minutes, unit: "min", limit: Limits.sessionMinutes)
                    .onChange(of: minutes) { _, value in
                        guard live.session != nil, !done else { return }
                        live.update { s, _ in s.durationMin = value.map { max(1, $0) } }
                    }
            } footer: {
                if session.trainedMs(LiveSession.nowMs) < session.elapsedMs(LiveSession.nowMs) {
                    Text("Nothing was logged for a long time, so the duration ends at your last set.")
                }
            }

            Section {
                TextField("Add a title", text: binding(\.title, ""))
                    .maxLength(binding(\.title, ""), 120)
                Picker(selection: binding(\.rpe, nil)) {
                    Text(verbatim: "–").tag(Double?.none)
                    ForEach(Array(stride(from: 1.0, through: 10.0, by: 0.5)), id: \.self) { value in
                        Text(verbatim: value.short()).tag(Double?.some(value))
                    }
                } label: {
                    Text("How hard was it?")
                }
                TextField("Notes (optional)", text: binding(\.notes, ""), axis: .vertical)
                    .maxLength(binding(\.notes, ""), 4000)
                    .lineLimit(2...6)
            } footer: {
                Text("Workout RPE: 1 very easy, 10 maximum effort.")
            }

            if let error {
                Section { ErrorText(message: error) }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, 28, for: .scrollContent)

        // Stacked, not overlaid with `safeAreaInset`: on a form pushed inside
        // the tab view the inset button ended up under the tab bar.
        return VStack(spacing: 0) {
            keepTrainingBar
            summary
            saveBar
        }
        .background { LiveAmbient(mood: .done, lightsOff: batterySaver) }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.visible, for: .tabBar)
        .preferredColorScheme(.dark)
        .navigationBarBackButtonHidden(true)
        .keepsTabBarVisible("liveFinish")
        .onAppear {
            if minutes == nil { minutes = session.durationMin ?? session.trainedMinutes(LiveSession.nowMs) }
        }
    }

    private var saveBar: some View {
        LVCta(mood: .done) {
            Task { await save() }
        } content: {
            if saving {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "checkmark")
                Text("Save workout")
            }
        }
        .disabled(saving || done)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func shownMs(_ session: LiveSession) -> Double {
        session.durationMin.map { Double($0) * 60_000 } ?? session.trainedMs(LiveSession.nowMs)
    }

    /// Leading action above the form, not the system toolbar: the live
    /// workout hides the nav bar, and showing it only on this screen left
    /// "Keep training" misaligned under the status bar.
    private var keepTrainingBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                dismiss()
            } label: {
                Text("Keep training")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LV.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .disabled(saving || done)
            .opacity(saving || done ? 0.45 : 1)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Never force-unwraps: text fields and pickers can still read or write
    /// their binding while the screen is being torn down after the session ended.
    private func binding<T>(_ path: WritableKeyPath<LiveSession, T>, _ fallback: T) -> Binding<T> {
        Binding(
            get: { live.session?[keyPath: path] ?? fallback },
            set: { value in
                guard live.session != nil, !done else { return }
                live.update { s, _ in s[keyPath: path] = value }
            }
        )
    }

    private func save() async {
        guard let session = live.session, !saving, !done else { return }
        // Close the keyboard first so no text field writes back during teardown.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        saving = true
        error = nil
        defer { saving = false }
        do {
            let now = LiveSession.nowMs
            let input = session.workoutInput(now)
            _ = try await APIClient.shared.createWorkout(input, person: appState.activePersonId)
            Analytics.send("Workout.liveFinished", [
                "exerciseCount": Analytics.exerciseCountBucket(input.exercises.count),
                "duration": Analytics.durationBucket(seconds: Double(input.durationMin ?? 0) * 60),
                "hasSessionType": session.exercises.contains { $0.item.isSession } ? "true" : "false",
            ])
            done = true
            live.success()
            live.didSave(sessionId: session.id)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct StatTile<Caption: View>: View {
    let value: String
    @ViewBuilder let label: Caption

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(.system(.title, design: .rounded, weight: .heavy))
                .monospacedDigit()
            label
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .padding(4)
        .lvGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Same numbers as the web finish screen (warm-up sets excluded).
private struct Stats {
    struct Highlight: Identifiable {
        let id: String
        let icon: String
        let label: LocalizedStringKey
        let value: String
        let exercise: LiveExercise
    }

    let exercises: Int
    let sets: Int
    let volume: Double
    let reps: Int
    let hold: Double
    let highlights: [Highlight]

    init(_ session: LiveSession) {
        let done = session.exercises.filter { !$0.item.sets.isEmpty }
        let all = done.flatMap { e in e.item.sets.map { (e: e, set: $0) } }
        let work = all.filter { !$0.set.isWarmup }
        exercises = done.count
        sets = all.count
        volume = work.reduce(0) { $0 + Double($1.set.reps ?? 0) * ($1.set.weightKg ?? 0) }
        reps = work.reduce(0) { $0 + ($1.set.reps ?? 0) }
        hold = work.reduce(0) { $0 + ($1.set.holdSeconds ?? 0) }

        func best(_ score: (WorkoutSet) -> Double) -> (e: LiveExercise, set: WorkoutSet)? {
            var top: (e: LiveExercise, set: WorkoutSet)?
            for x in work where score(x.set) > 0 {
                if let t = top, score(x.set) <= score(t.set) { continue }
                top = x
            }
            return top
        }
        var list: [Highlight] = []
        let heaviest = best { $0.weightKg ?? 0 }
        if let h = heaviest {
            list.append(.init(id: "heavy", icon: "scalemass", label: "Heaviest set", value: LiveFormat.set(h.set), exercise: h.e))
        }
        if let r = best({ Double($0.reps ?? 0) }), r.set != heaviest?.set || r.e.id != heaviest?.e.id {
            list.append(.init(id: "reps", icon: "repeat", label: "Most reps", value: LiveFormat.set(r.set), exercise: r.e))
        }
        if let l = best({ $0.holdSeconds ?? 0 }) {
            list.append(.init(id: "hold", icon: "timer", label: "Longest hold", value: Clock.text(l.set.holdSeconds ?? 0), exercise: l.e))
        }
        highlights = list
    }
}
