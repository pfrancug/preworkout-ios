import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(LiveStore.self) private var live

    var body: some View {
        content
            .onChange(of: appState.phase) { _, newPhase in
                if case .needsLogin = newPhase {
                    exercises.reset()
                    live.unload()
                }
            }
            .onChange(of: appState.accountDeletedCount) { _, _ in
                exercises.reset(clearPreferences: true)
                live.unload()
            }
            .onChange(of: appState.account?.id) { oldId, newId in
                if oldId != newId {
                    exercises.reset()
                    live.unload()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch appState.phase {
        case .checking:
            ZStack {
                Color.black.ignoresSafeArea()
                ProgressView()
                    .tint(.white)
            }
        case .needsLogin:
            LoginView()
        case .offline(let message):
            ContentUnavailableView {
                Label("Brak połączenia", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Spróbuj ponownie") { Task { await appState.bootstrap() } }
                    .buttonStyle(.borderedProminent)
            }
        case .ready:
            MainTabView()
                // Every screen reloads its data when the active person changes.
                .id(appState.activePersonId)
        }
    }
}

struct MainTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(ExerciseStore.self) private var exercises
    @Environment(LiveStore.self) private var live

    enum Tab: String {
        case today, workouts, calendar, body, profile
    }

    /// Survives the re-creation on person switch; reset to Today at launch.
    @AppStorage("preworkout.tab") private var tab: Tab = .today
    /// The running live workout is shown in the first tab instead of Today.
    @State private var liveOpen = false
    @State private var whatsNew = WhatsNewStore.shared
    private let outbox = Outbox.shared

    var body: some View {
        TabView(selection: $tab) {
            firstTab
                .tabItem {
                    if liveActive {
                        Label("Na żywo", systemImage: "record.circle.fill")
                    } else {
                        Label("Dziś", systemImage: "house")
                    }
                }
                .badge(liveActive ? Text(verbatim: "●") : nil)
                .tag(Tab.today)
            WorkoutsView()
                .outboxBadge()
                .tabItem { Label("Treningi", systemImage: "dumbbell") }
                .tag(Tab.workouts)
            CalendarView()
                .outboxBadge()
                .tabItem { Label("Kalendarz", systemImage: "calendar") }
                .tag(Tab.calendar)
            BodyView()
                .outboxBadge()
                .tabItem { Label("Ciało", systemImage: "figure.arms.open") }
                .tag(Tab.body)
            ProfileView()
                .outboxBadge()
                .tabItem { Label("Profil", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
        }
        .sheet(isPresented: $whatsNew.showSheet) {
            WhatsNewSheet(items: whatsNew.highlights)
        }
        .alert(
            "Nie zapisano zmiany",
            isPresented: Binding(
                get: { outbox.rejectedMessage != nil },
                set: { if !$0 { outbox.rejectedMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(outbox.rejectedMessage ?? "")
        }
        .onChange(of: tab) { _, _ in live.presented = liveActive && tab == .today }
        .onChange(of: liveOpen) { _, _ in live.presented = liveActive && tab == .today }
        .onChange(of: live.session == nil) { _, ended in
            if ended { liveOpen = false }
        }
        .onChange(of: live.savedCount) { tab = .workouts }
        .onChange(of: live.presentLiveCount) { liveOpen = true; tab = .today }
        .task {
            whatsNew.checkOnLaunch()
            live.exerciseName = { [exercises] id in exercises.name(id) }
            await live.load(person: appState.activePersonId)
            live.presented = liveActive && tab == .today
        }
    }

    private var liveActive: Bool { live.session != nil && liveOpen }

    @ViewBuilder private var firstTab: some View {
        if liveActive {
            // Pending-sync badge also during a live workout (N8), not only on Today.
            LiveTab()
                .outboxBadge()
        } else {
            TodayView(
                onStart: {
                    if live.session == nil { live.start() }
                    liveOpen = true
                    tab = .today
                },
                onResume: {
                    liveOpen = true
                    tab = .today
                },
                onOpenCalendar: { tab = .calendar }
            )
            .outboxBadge()
        }
    }
}
