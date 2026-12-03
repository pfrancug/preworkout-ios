import SwiftUI

/// Tab: the active person's profile card (opens the editor), person switch, app settings and info.
struct ProfileView: View {
    @State private var whatsNew = WhatsNewStore.shared
    @Environment(AppState.self) private var appState
    @State private var state: LoadState<UserSettings> = .idle
    @State private var goal: NutritionGoal?

    var body: some View {
        @Bindable var appState = appState
        NavigationStack {
            Form {
                switch state {
                case .idle, .loading:
                    Section { ProgressView().frame(maxWidth: .infinity) }
                case .failed(let message):
                    Section {
                        ErrorText(message: message)
                        Button("Spróbuj ponownie") { Task { await load() } }
                    }
                case .loaded(let settings):
                    profileCard(settings)
                }

                if appState.people.count > 1 {
                    Section {
                        Picker(selection: $appState.activePersonId) {
                            ForEach(appState.people) { person in
                                Text(person.displayName).tag(person.id)
                            }
                        } label: {
                            IconLabel("Osoba", icon: "person.2")
                        }
                    } footer: {
                        Text("Treningi, profil i cel dotyczą wybranej osoby.")
                    }
                }

                Section {
                    NavigationLink {
                        CalculatorView()
                    } label: {
                        IconRow("Cel dzienny", icon: "target", value: goalSummary)
                    }
                } header: {
                    Text("Cele")
                }

                if let account = appState.account {
                    Section {
                        if let email = account.email, !email.isEmpty {
                            LabeledContent("E-mail", value: email)
                        }
                        if account.appleLinked {
                            Label("Połączono z Apple ID", systemImage: "checkmark.circle.fill")
                        }
                    } header: {
                        Text("Konto")
                    }
                }

                Section {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        IconRow("Ustawienia", icon: "gearshape", badge: whatsNew.hasUnseen)
                    }
                }
            }
            .navigationTitle("Profil")
            .refreshable { await load() }
            .sensoryFeedback(.selection, trigger: appState.activePersonId)
        }
        .appNavigationChrome()
        .keepsTabBarVisible("profile")
        .task {
            if state.isIdle { await load() }
        }
    }

    private func profileCard(_ settings: UserSettings) -> some View {
        Section {
            NavigationLink {
                EditProfileView(settings: settings) { updated in
                    state = .loaded(updated)
                }
            } label: {
                HStack(spacing: 16) {
                    AvatarView(url: settings.avatarUrl, name: displayName(settings))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName(settings))
                            .font(.title2.bold())
                        if let summary = ProfileSummary.text(settings) {
                            Text(summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityHint(Text("Edytuj profil"))
        }
    }

    private var goalSummary: String {
        guard let goal, goal.kcal != nil || goal.protein != nil || goal.fat != nil || goal.carbs != nil else {
            return String(localized: "Brak celu")
        }
        return GoalFormat.summary(goal.kcal, goal.protein, goal.fat, goal.carbs)
    }

    private func displayName(_ settings: UserSettings) -> String {
        let name = settings.displayName
        if !name.isEmpty { return name }
        return appState.activePerson?.displayName ?? String(localized: "Ja")
    }

    private func load() async {
        let person = appState.activePersonId
        if state.value == nil, let cached: UserSettings = DiskCache.read("settings", person: person) {
            state = .loaded(cached)
        }
        if goal == nil, let cached: NutritionGoal = DiskCache.read("goals", person: person) { goal = cached }
        Task { goal = try? await APIClient.shared.goal(person: person) }
        do {
            state = .loaded(try await APIClient.shared.settings(person: person))
        } catch {
            guard !Task.isCancelled else { return }
            if state.value == nil { state = .failed(error.localizedDescription) }
        }
    }
}

enum ProfileSummary {
    /// "Mężczyzna · 30 lat · 180 cm", nil when nothing is set.
    static func text(_ s: UserSettings) -> String? {
        var parts: [String] = []
        if s.sex == "male" || s.sex == "female" { parts.append(String(localized: Labels.sex(s.sex))) }
        if let age = s.effectiveAge { parts.append(String(localized: "\(age) lat")) }
        if let height = Int(s.height), height > 0 { parts.append("\(height) cm") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
