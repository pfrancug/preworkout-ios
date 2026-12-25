import SwiftUI

/// Calculator input the user can edit; it is written to the profile.
enum CalculatorField: String, Codable, CaseIterable {
    case sex, age, height, weight, activity
}

/// Everything the calculator shows, kept per person on the phone so the tab
/// opens with real values at once. Empty until something is known: no
/// made-up defaults.
struct CalculatorCache: Codable, Equatable {
    var male: Bool?
    var age: Int?
    var height: Double?
    var weight: Double?
    var weightDate: String?
    var activity: Double?
    /// Last values seen on the server: applied again only when they change there,
    /// so a local edit isn't overwritten by every refresh.
    var serverSex: String?
    var serverAge: Int?
    var serverHeight: Double?
    var serverWeight: Double?
    var serverWeightDate: String?
    var serverActivity: Double?
    var serverCalcWeight: Double?
    var goal: NutritionGoal?
    /// Edits not yet written to the profile; the server must not overwrite them.
    var pending: Set<CalculatorField>?
    var goalLoaded = false
    var history: [NutritionGoalVersion] = []

    private static func key(_ person: String) -> String { "preworkout.calculator.\(person)" }

    static func load(_ person: String) -> CalculatorCache? {
        guard let data = UserDefaults.standard.data(forKey: key(person)),
              var cache = try? JSONDecoder().decode(CalculatorCache.self, from: data) else { return nil }
        cache.sanitize()
        return cache
    }

    /// Drops values outside the sane ranges (older builds could store absurd numbers).
    mutating func sanitize() {
        func keep(_ value: Int?, _ limit: NumericLimit) -> Int? {
            guard let value, limit.contains(Double(value)) else { return nil }
            return value
        }
        age = keep(age, Limits.ageYears)
        serverAge = keep(serverAge, Limits.ageYears)
        height = height.within(Limits.heightCm)
        serverHeight = serverHeight.within(Limits.heightCm)
        weight = weight.within(Limits.bodyWeightKg)
        serverWeight = serverWeight.within(Limits.bodyWeightKg)
        serverCalcWeight = serverCalcWeight.within(Limits.bodyWeightKg)
        if let a = activity, !(a.isFinite && (1...2).contains(a)) { activity = nil }
        if let a = serverActivity, !(a.isFinite && (1...2).contains(a)) { serverActivity = nil }
        if let g = goal, [g.kcal, g.protein, g.fat, g.carbs].contains(where: { !($0 ?? 0).isFinite || ($0 ?? 0) > Limits.goalKcal.max || ($0 ?? 0) < 0 }) {
            goal = nil
            goalLoaded = false
        }
    }

    var pendingFields: Set<CalculatorField> { pending ?? [] }

    mutating func markPending(_ field: CalculatorField) {
        pending = pendingFields.union([field])
    }

    /// Takes over profile values that changed on the server, except edited fields.
    mutating func apply(_ settings: UserSettings) {
        let edited = pendingFields
        if !edited.contains(.sex), !settings.sex.isEmpty, settings.sex != serverSex {
            serverSex = settings.sex
            male = settings.sex == "male"
        }
        if !edited.contains(.age), let value = Int(settings.age), Limits.ageYears.contains(Double(value)), value != serverAge {
            serverAge = value
            age = value
        }
        if !edited.contains(.height), let value = CaloriesLogic.parseNumber(settings.height).within(Limits.heightCm),
           value != serverHeight {
            serverHeight = value
            height = value
        }
        if !edited.contains(.activity), let value = settings.activity, value != serverActivity {
            serverActivity = value
            activity = value
        }
        if !edited.contains(.weight), let value = CaloriesLogic.parseWeight(settings.weight), value != serverCalcWeight {
            serverCalcWeight = value
            weight = value
        }
    }

    /// `settings` with only the edited fields replaced.
    func merged(into settings: UserSettings) -> UserSettings {
        var result = settings
        let edited = pendingFields
        if edited.contains(.sex), let male { result.sex = male ? "male" : "female" }
        // With a valid birth date the server computes the age and the field is read-only. A date
        // outside 10–100 years is refused with every save, so the typed age replaces it.
        if edited.contains(.age), result.birthDate.flatMap({ BirthDate.validAge(from: $0) }) == nil,
           let age, Limits.ageYears.contains(Double(age)) {
            result.birthDate = nil
            result.age = String(age)
        }
        if edited.contains(.height), let height, Limits.heightCm.contains(height) {
            result.height = CaloriesLogic.weightText(height)
        }
        if edited.contains(.weight), let weight, Limits.bodyWeightKg.contains(weight) {
            result.weight = CaloriesLogic.weightText(weight)
        }
        if edited.contains(.activity) { result.activity = activity }
        return result
    }

    /// `saved` reached the profile; fields edited again since `sent` stay pending.
    mutating func didSave(_ saved: UserSettings, sent: CalculatorCache) {
        var left = pendingFields
        if male == sent.male { left.remove(.sex) }
        if age == sent.age { left.remove(.age) }
        if height == sent.height { left.remove(.height) }
        if weight == sent.weight { left.remove(.weight) }
        if activity == sent.activity { left.remove(.activity) }
        pending = left
        serverSex = saved.sex
        if let value = Int(saved.age), Limits.ageYears.contains(Double(value)) { serverAge = value }
        if let value = CaloriesLogic.parseNumber(saved.height).within(Limits.heightCm) { serverHeight = value }
        serverActivity = saved.activity
        serverCalcWeight = CaloriesLogic.parseWeight(saved.weight)
    }

    func save(_ person: String) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(person)) }
    }
}

struct CalculatorView: View {
    @Environment(AppState.self) private var appState

    @State private var data = CalculatorCache()
    @State private var restored = false
    @State private var profile: UserSettings?
    @State private var persistTask: Task<Void, Never>?
    /// Failure of writing the inputs to the profile.
    @State private var syncError: String?
    /// Bumped by a goal save, so an older in-flight refresh does not undo it.
    @State private var goalRevision = 0
    /// Bumped by a profile write, for the same reason.
    @State private var profileRevision = 0
    /// Calorie goal below the recommended minimum, waiting for confirmation.
    @State private var lowGoal: LowGoal?

    private struct LowGoal: Identifiable {
        let kcal: Int
        let isPlan: Bool
        var id: Int { kcal }
    }

    // Saved goal
    @State private var goalState: LoadState<NutritionGoal?> = .idle
    @State private var goal = NutritionGoalInput()
    @State private var saving = false
    @State private var savingPlan: Int?
    @State private var error: String?
    @State private var saved = 0
    @State private var confirmClear = false
    @State private var confirmPlanOff = false
    @State private var showEquation = false

    private var result: Calculator.Result? { CaloriesLogic.result(cache: data) }

    private var savedGoal: NutritionGoal? { goalState.value ?? nil }

    /// Calculator inputs still empty, in form order.
    private var missingFields: [String] { CaloriesLogic.missingFields(cache: data) }

    var body: some View {
        Form {
            inputSection
            if let result {
                resultSection(result)
                plansSection(result)
            } else {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Missing: \(ListFormatter.localizedString(byJoining: missingFields))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("Fill them in to see your needs and pick a calorie plan.")
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "list.bullet.clipboard").foregroundStyle(.orange)
                    }
                } header: {
                    Text("Calorie plan")
                }
            }
            goalSection
            historySection
            equationSection
        }
        .navigationTitle("Calories")
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh() }
        .sensoryFeedback(.success, trigger: saved)
        .sensoryFeedback(.error, trigger: error) { _, new in new != nil }
        .alert("Remove the daily goal?", isPresented: $confirmClear) {
            Button("Remove goal", role: .destructive) { Task { await save(clear: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The removal is kept in the goal history.")
        }
        .alert("Turn off the calorie plan?", isPresented: $confirmPlanOff) {
            Button("Turn off plan", role: .destructive) { Task { await save(clear: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your daily goal will be removed. The change is kept in the goal history.")
        }
        .alert("Set a very low calorie goal?", isPresented: Binding(
            get: { lowGoal != nil }, set: { if !$0 { lowGoal = nil } }
        ), presenting: lowGoal) { low in
            Button("Set anyway", role: .destructive) {
                Task {
                    if low.isPlan { await choose(low.kcal) } else { await save(clear: false) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { low in
            Text("\(low.kcal) kcal is below the recommended minimum of \(minimumKcal) kcal a day. Go that low only under medical supervision.")
        }
        .onAppear(perform: restore)
        .onChange(of: data) { _, value in
            value.save(appState.activePersonId)
        }
        // A message about the previous values must not stay next to corrected ones.
        .onChange(of: goal) { error = nil }
        .task { await refresh() }
    }

    // MARK: Sections

    private var inputSection: some View {
        CalculatorInputSection(male: maleInput, age: ageInput, height: heightInput,
                               weight: weightInput, activity: activityInput,
                               birthDate: profile?.birthDate, weightDate: data.weightDate,
                               serverWeight: data.serverWeight, error: syncError)
    }

    // Only these bindings count as edits; cached and server values never do.

    private var maleInput: Binding<Bool?> {
        Binding(get: { data.male }, set: { value in
            MainActor.assumeIsolated { if data.male != value { data.male = value; edited(.sex) } }
        })
    }

    private var ageInput: Binding<Int?> {
        Binding(get: { data.age }, set: { value in
            MainActor.assumeIsolated { if data.age != value { data.age = value; edited(.age) } }
        })
    }

    private var heightInput: Binding<Double?> {
        Binding(get: { data.height }, set: { value in
            MainActor.assumeIsolated { if data.height != value { data.height = value; edited(.height) } }
        })
    }

    private var weightInput: Binding<Double?> {
        Binding(get: { data.weight }, set: { value in
            MainActor.assumeIsolated { if data.weight != value { data.weight = value; edited(.weight) } }
        })
    }

    private var activityInput: Binding<Double?> {
        Binding(get: { data.activity }, set: { value in
            MainActor.assumeIsolated { if data.activity != value { data.activity = value; edited(.activity) } }
        })
    }

    private var minimumKcal: Int { CaloriesLogic.minimumKcal(male: data.male) }

    private func resultSection(_ result: Calculator.Result) -> some View {
        CalculatorResultSection(result: result)
    }

    /// Active plan = the saved daily goal's calories.
    private var activeKcal: Int? { CaloriesLogic.activeKcal(savedGoal: savedGoal) }

    private func plansSection(_ result: Calculator.Result) -> some View {
        CalculatorPlansSection(result: result, activeKcal: activeKcal, saving: saving,
                               savingPlan: savingPlan, minimumKcal: minimumKcal,
                               onChoose: { plan in
                                   if CaloriesLogic.isBelowMinimum(Double(plan.kcal), male: data.male) {
                                       lowGoal = LowGoal(kcal: plan.kcal, isPlan: true)
                                   } else {
                                       Task { await choose(plan.kcal) }
                                   }
                               },
                               onTurnOff: { confirmPlanOff = true })
    }

    private var goalSection: some View {
        CalculatorGoalSection(goalState: goalState, goal: $goal, saving: saving,
                              savingPlan: savingPlan, error: error,
                              minimumKcal: minimumKcal,
                              onRetry: { Task { await refresh() } },
                              onSave: {
                                  if let message = CaloriesLogic.validationError(for: CaloriesLogic.cleanedGoalInput(goal)) {
                                      error = message
                                  } else if CaloriesLogic.isBelowMinimum(goal.kcal, male: data.male) {
                                      lowGoal = LowGoal(kcal: Calculator.jsRound(goal.kcal ?? 0), isPlan: false)
                                  } else {
                                      Task { await save(clear: false) }
                                  }
                              },
                              onRemove: { confirmClear = true })
    }

    private var historySection: some View {
        CalculatorHistorySection(history: data.history)
    }

    private var equationSection: some View {
        CalculatorEquationSection(showEquation: $showEquation)
    }

    // MARK: Data

    /// Cached values first (no flash of defaults or spinners).
    private func restore() {
        guard !restored else { return }
        restored = true
        let person = appState.activePersonId
        profile = DiskCache.read("settings", person: person)
        guard let cached = CalculatorCache.load(person) else { return }
        data = cached
        if cached.goalLoaded {
            goalState = .loaded(cached.goal)
            goal = CaloriesLogic.goalInput(cached.goal)
        }
    }

    /// Silent refresh from the server; only what changed there is applied.
    private func refresh() async {
        restore()
        let person = appState.activePersonId
        if goalState.value == nil { goalState = .loading }
        let revision = goalRevision
        let profileBefore = profileRevision
        async let goalTask = APIClient.shared.goal(person: person)
        async let historyTask = APIClient.shared.goalHistory(person: person)
        async let settingsTask = APIClient.shared.settings(person: person)
        async let weightTask = APIClient.shared.latestWeight(person: person)
        do {
            let current = try await goalTask
            if revision == goalRevision {
                // Keep unsaved edits of the goal fields.
                if goal == CaloriesLogic.goalInput(data.goal) || !data.goalLoaded { goal = CaloriesLogic.goalInput(current) }
                goalState = .loaded(current)
                data.goal = current
                data.goalLoaded = true
            }
        } catch {
            if !Task.isCancelled && goalState.value == nil { goalState = .failed(UserMessage.text(for: error)) }
        }
        if let history = try? await historyTask, revision == goalRevision {
            data.history = CaloriesLogic.sortedHistory(history)
        }
        let settings = try? await settingsTask
        if let settings, profileBefore == profileRevision {
            profile = settings
            data.apply(settings)
        }
        // Diary weight fills the field only when the profile has no calculator weight yet.
        if data.serverCalcWeight == nil, let latest = try? await weightTask,
           !data.pendingFields.contains(.weight),
           latest.kg != data.serverWeight || latest.date != data.serverWeightDate {
            data.serverWeight = latest.kg
            data.serverWeightDate = latest.date
            data.weight = latest.kg
            data.weightDate = latest.date
        }
        guard let settings, profileBefore == profileRevision else { return }
        // First sync: upload age, activity or weight that lived only on the phone.
        if settings.birthDate == nil && settings.age.isEmpty && data.age != nil { data.markPending(.age) }
        if settings.activity == nil && data.activity != nil { data.markPending(.activity) }
        if CaloriesLogic.parseWeight(settings.weight) == nil && data.weight != nil { data.markPending(.weight) }
        await persistCalculatorFields()
    }

    private func edited(_ field: CalculatorField) {
        data.markPending(field)
        syncError = nil
        queuePersist()
    }

    private func queuePersist() {
        persistTask?.cancel()
        persistTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            // A later edit restarts the delay but must not cancel a write in flight.
            Task { await persistCalculatorFields() }
        }
    }

    /// Writes edited inputs into the profile so they follow the account. Never
    /// without a loaded profile: the PUT replaces the whole record.
    private func persistCalculatorFields() async {
        let person = appState.activePersonId
        guard !person.isEmpty, !data.pendingFields.isEmpty else { return }
        let loaded: UserSettings?
        if Outbox.shared.hasPending(kind: .profile, person: person, key: "settings") {
            // The queued profile is newer than what the server would answer.
            loaded = DiskCache.read("settings", person: person)
        } else {
            loaded = try? await APIClient.shared.settings(person: person)
        }
        // Not loaded: the edit stays pending and goes out on a later refresh.
        guard let loaded else { return }
        let sent = data
        let settings = sent.merged(into: loaded)
        do {
            if settings != loaded { try await APIClient.shared.saveSettings(settings, person: person) }
            profile = settings
            profileRevision += 1
            data.didSave(settings, sent: sent)
            syncError = nil
        } catch {
            syncError = UserMessage.text(for: error)
        }
    }

    /// Plan picked: its calories become the daily goal right away (macros stay).
    private func choose(_ kcal: Int) async {
        savingPlan = kcal
        defer { savingPlan = nil }
        goal.kcal = Double(kcal)
        await save(clear: false)
    }

    private func save(clear: Bool) async {
        let body: NutritionGoalInput
        if clear {
            body = NutritionGoalInput()
        } else {
            body = CaloriesLogic.cleanedGoalInput(goal)
            if let validationError = CaloriesLogic.validationError(for: body) {
                error = validationError
                return
            }
        }
        saving = true
        error = nil
        goalRevision += 1
        defer { saving = false }
        do {
            let saved = try await APIClient.shared.saveGoal(body, person: appState.activePersonId)
            let current = CaloriesLogic.currentGoal(fromSaved: saved)
            goalState = .loaded(current)
            data.goal = current
            data.goalLoaded = true
            goalRevision += 1
            goal = body
            self.saved += 1
            if let history = try? await APIClient.shared.goalHistory(person: appState.activePersonId) {
                data.history = CaloriesLogic.sortedHistory(history)
            }
        } catch {
            self.error = UserMessage.text(for: error)
        }
    }
}
