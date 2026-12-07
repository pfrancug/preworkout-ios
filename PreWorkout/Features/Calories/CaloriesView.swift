import SwiftUI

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

    func save(_ person: String) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(person)) }
    }
}

struct CalculatorView: View {
    @Environment(AppState.self) private var appState
    @ScaledMetric(relativeTo: .largeTitle) private var tdeeNumberSize: CGFloat = 52

    @State private var data = CalculatorCache()
    @State private var restored = false
    @State private var profile: UserSettings?
    @State private var persistTask: Task<Void, Never>?
    @State private var applyingServer = false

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
        .onAppear(perform: restore)
        .onChange(of: data) { _, value in
            value.save(appState.activePersonId)
            queuePersist()
        }
        .task { await refresh() }
    }

    // MARK: Sections

    private var inputSection: some View {
        Section {
            Picker("Sex", selection: $data.male) {
                Text("Male").tag(Bool?.some(true))
                Text("Female").tag(Bool?.some(false))
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            if let birthDate = profile?.birthDate, let age = BirthDate.validAge(from: birthDate) {
                LabeledContent("Age") {
                    Text("\(age) years").foregroundStyle(.secondary)
                }
            } else {
                IntField("Age", value: $data.age, unit: String(localized: "yrs"), limit: Limits.ageYears)
            }
            DecimalField("Height", value: $data.height, unit: "cm", limit: Limits.heightCm)
            DecimalField("weight.bodyWeight", value: $data.weight, unit: "kg", limit: Limits.bodyWeightKg)
            Picker("Activity level", selection: $data.activity) {
                Text("Choose").tag(Double?.none)
                ForEach(Calculator.activities) { option in
                    VStack(alignment: .leading) {
                        Text(option.title)
                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(Double?.some(option.value))
                }
            }
            .pickerStyle(.navigationLink)
        } header: {
            Text("Your details")
        } footer: {
            if let date = data.weightDate, data.weight != nil, data.weight == data.serverWeight {
                Text("Weight from the diary: \(DayString.label(date)).")
            }
        }
    }

    private func resultSection(_ result: Calculator.Result) -> some View {
        Section {
            VStack(spacing: 4) {
                Text("Daily energy expenditure (TDEE)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(result.maintain.grouped)
                    .font(.system(size: tdeeNumberSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: result.maintain)
                Text("kcal / day")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            LabeledContent("Basal metabolic rate (BMR)") {
                Text(verbatim: "\(result.bmr.grouped) kcal").monospacedDigit()
            }
        }
    }

    /// Active plan = the saved daily goal's calories.
    private var activeKcal: Int? { CaloriesLogic.activeKcal(savedGoal: savedGoal) }

    private func plansSection(_ result: Calculator.Result) -> some View {
        let list = CaloriesLogic.plans(for: result)
        let active = activeKcal
        let matches = list.contains { $0.kcal == active }
        return Section {
            ForEach(list) { plan in
                planCard(plan, isActive: plan.kcal == active)
            }
            if let active, !matches {
                HStack(spacing: 12) {
                    Image(systemName: "target")
                        .foregroundStyle(.tint)
                        .frame(width: 36, height: 36)
                        .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom goal")
                        Text("Doesn't match any plan").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(verbatim: "\(active.grouped) kcal").font(.headline).monospacedDigit()
                    ActiveBadge()
                }
            }
            if active != nil {
                Button("Turn off plan", systemImage: "xmark.circle", role: .destructive) { confirmPlanOff = true }
                    .disabled(saving)
            }
        } header: {
            Text("Choose a calorie plan")
        } footer: {
            if active == nil {
                Text("No active plan. Tap a plan to set it as your daily goal.")
            } else {
                Text("Tap another plan to switch. Tap the active plan or “Turn off plan” to turn it off.")
            }
        }
    }

    private func planCard(_ plan: CaloriesLogic.Plan, isActive: Bool) -> some View {
        Button {
            if isActive {
                confirmPlanOff = true
            } else {
                Task { await choose(plan.kcal) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: plan.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isActive ? .white : plan.color)
                    .frame(width: 36, height: 36)
                    .background(isActive ? plan.color : plan.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.title)
                        .fontWeight(isActive ? .semibold : .regular)
                        .foregroundStyle(.primary)
                    if plan.deficit > 0 {
                        Text("−\(plan.deficit) kcal deficit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(plan.kcal.grouped).font(.headline).monospacedDigit().foregroundStyle(.primary)
                    if isActive {
                        ActiveBadge()
                    } else {
                        Text("kcal / day").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Group {
                    if savingPlan == plan.kcal {
                        ProgressView()
                    } else {
                        Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(isActive ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    }
                }
                .frame(width: 28)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .disabled(saving)
        .listRowBackground(isActive ? plan.color.opacity(0.12) : Color(.secondarySystemGroupedBackground))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityHint(isActive ? Text("Tap to turn off the plan") : Text("Tap to set as your daily goal"))
    }

    @ViewBuilder
    private var goalSection: some View {
        Section {
            switch goalState {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity)
            case .failed(let message):
                ErrorText(message: message)
                Button("Try again") { Task { await refresh() } }
            case .loaded(let current):
                if let current, let updated = current.updatedAt {
                    LabeledContent("Saved goal") {
                        Text(GoalFormat.summary(current.kcal, current.protein, current.fat, current.carbs))
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityHint(Text(DayString.label(String(updated.prefix(10)))))
                }
                DecimalField("Calories", value: $goal.kcal, unit: "kcal", limit: Limits.goalKcal)
                DecimalField("Protein", value: $goal.protein, unit: "g", limit: Limits.goalMacroGrams)
                DecimalField("nutrition.fatGoalField", value: $goal.fat, unit: "g", limit: Limits.goalMacroGrams)
                DecimalField("Carbs", value: $goal.carbs, unit: "g", limit: Limits.goalMacroGrams)
                Button {
                    Task { await save(clear: false) }
                } label: {
                    HStack {
                        Text("Save goal").bold()
                        Spacer()
                        if saving && savingPlan == nil { ProgressView() }
                    }
                }
                .disabled(saving || (goal.kcal ?? 0) <= 0)
                if (goal.kcal ?? 0) <= 0 {
                    Text("Enter the daily goal calories to save.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if current != nil {
                    Button("Remove goal", role: .destructive) { confirmClear = true }
                        .disabled(saving)
                }
                if let error { ErrorText(message: error) }
            }
        } header: {
            Text("Daily goal")
        } footer: {
            Text("A day counts as on target when the value is within ±10% of the goal. Macros are optional. Goal changes are kept in the history.")
        }
    }

    @ViewBuilder
    private var historySection: some View {
        if data.history.count >= 2 {
            Section {
                ForEach(data.history.prefix(6)) { version in
                    GoalVersionRow(version: version)
                }
                if data.history.count > 6 {
                    NavigationLink("Full history") { GoalHistoryView(history: data.history) }
                }
            } header: {
                Text("Goal history")
            }
        }
    }

    private var equationSection: some View {
        Section {
            DisclosureGroup("How is this calculated?", isExpanded: $showEquation) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The Mifflin-St Jeor equation is considered the most accurate for calculating basal metabolic rate (BMR).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Male").font(.footnote.bold())
                        Text("BMR = 10 × kg + 6.25 × cm − 5 × age + 5")
                            .font(.footnote.monospaced())
                        Text("Female").font(.footnote.bold()).padding(.top, 4)
                        Text("BMR = 10 × kg + 6.25 × cm − 5 × age − 161")
                            .font(.footnote.monospaced())
                    }
                    Text("TDEE = BMR × activity factor")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: Data

    /// Cached values first (no flash of defaults or spinners).
    private func restore() {
        guard !restored else { return }
        restored = true
        guard let cached = CalculatorCache.load(appState.activePersonId) else { return }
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
        async let goalTask = APIClient.shared.goal(person: person)
        async let historyTask = APIClient.shared.goalHistory(person: person)
        async let settingsTask = APIClient.shared.settings(person: person)
        async let weightTask = APIClient.shared.latestWeight(person: person)
        do {
            let current = try await goalTask
            // Keep unsaved edits of the goal fields.
            if goal == CaloriesLogic.goalInput(data.goal) || !data.goalLoaded { goal = CaloriesLogic.goalInput(current) }
            goalState = .loaded(current)
            data.goal = current
            data.goalLoaded = true
        } catch {
            if !Task.isCancelled && goalState.value == nil { goalState = .failed(error.localizedDescription) }
        }
        if let history = try? await historyTask {
            data.history = CaloriesLogic.sortedHistory(history)
        }
        applyingServer = true
        defer { applyingServer = false }
        if let settings = try? await settingsTask {
            profile = settings
            if !settings.sex.isEmpty, settings.sex != data.serverSex {
                data.serverSex = settings.sex
                data.male = settings.sex == "male"
            }
            if let age = Int(settings.age), Limits.ageYears.contains(Double(age)), age != data.serverAge {
                data.serverAge = age
                data.age = age
            }
            if let height = Double(settings.height).within(Limits.heightCm), height != data.serverHeight {
                data.serverHeight = height
                data.height = height
            }
            if let activity = settings.activity, activity != data.serverActivity {
                data.serverActivity = activity
                data.activity = activity
            }
            if let kg = CaloriesLogic.parseWeight(settings.weight), kg != data.serverCalcWeight {
                data.serverCalcWeight = kg
                data.weight = kg
            }
        }
        // Diary weight fills the field only when the profile has no calculator weight yet.
        if data.serverCalcWeight == nil, let latest = try? await weightTask,
           latest.kg != data.serverWeight || latest.date != data.serverWeightDate {
            data.serverWeight = latest.kg
            data.serverWeightDate = latest.date
            data.weight = latest.kg
            data.weightDate = latest.date
        }
        // First sync: upload activity or weight that lived only on the phone.
        let settings = profile
        if (settings?.activity == nil && data.activity != nil)
            || (CaloriesLogic.parseWeight(settings?.weight ?? "") == nil && data.weight != nil) {
            applyingServer = false
            await persistCalculatorFields()
        }
    }

    private func queuePersist() {
        guard !applyingServer else { return }
        persistTask?.cancel()
        persistTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await persistCalculatorFields()
        }
    }

    /// Writes calculator inputs into the profile so they follow the account.
    private func persistCalculatorFields() async {
        let person = appState.activePersonId
        guard !person.isEmpty else { return }
        var settings = profile
            ?? DiskCache.read("settings", person: person)
            ?? UserSettings(name: "", age: "", height: "", sex: "")
        if let male = data.male { settings.sex = male ? "male" : "female" }
        // With a birth date the server computes the age; the field is read-only then.
        if settings.birthDate == nil, let age = data.age, Limits.ageYears.contains(Double(age)) { settings.age = String(age) }
        if let height = data.height, Limits.heightCm.contains(height) {
            settings.height = CaloriesLogic.weightText(height)
        }
        if let weight = data.weight, Limits.bodyWeightKg.contains(weight) { settings.weight = CaloriesLogic.weightText(weight) }
        settings.activity = data.activity
        do {
            try await APIClient.shared.saveSettings(settings, person: person)
            profile = settings
            data.serverSex = settings.sex
            if let age = Int(settings.age), Limits.ageYears.contains(Double(age)) { data.serverAge = age }
            if let height = Double(settings.height).within(Limits.heightCm) { data.serverHeight = height }
            data.serverActivity = settings.activity
            data.serverCalcWeight = CaloriesLogic.parseWeight(settings.weight)
        } catch {
            if self.error == nil { self.error = error.localizedDescription }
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
        defer { saving = false }
        do {
            let saved = try await APIClient.shared.saveGoal(body, person: appState.activePersonId)
            let current = CaloriesLogic.currentGoal(fromSaved: saved)
            goalState = .loaded(current)
            data.goal = current
            data.goalLoaded = true
            goal = body
            self.saved += 1
            if let history = try? await APIClient.shared.goalHistory(person: appState.activePersonId) {
                data.history = CaloriesLogic.sortedHistory(history)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Green "Active" capsule on the active calorie plan.
private struct ActiveBadge: View {
    var body: some View {
        Text("Active")
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.green, in: Capsule())
    }
}

struct GoalVersionRow: View {
    let version: NutritionGoalVersion

    var body: some View {
        LabeledContent {
            if version.isRemoval {
                Text("goal removed").foregroundStyle(.secondary)
            } else {
                Text(GoalFormat.summary(version.kcal, version.protein, version.fat, version.carbs))
                    .font(.footnote)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
        } label: {
            Text(DayString.label(version.validFrom))
        }
    }
}

struct GoalHistoryView: View {
    let history: [NutritionGoalVersion]

    var body: some View {
        List(history) { GoalVersionRow(version: $0) }
            .navigationTitle("Goal history")
            .navigationBarTitleDisplayMode(.inline)
    }
}
