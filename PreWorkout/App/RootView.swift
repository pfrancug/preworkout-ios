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
                exercises.reset()
                live.unload()
            }
            .onChange(of: appState.account?.id) { oldId, newId in
                // At launch there is nothing of another account to drop yet.
                if oldId != nil, oldId != newId {
                    exercises.reset()
                    live.unload()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .exerciseIdRemapped)) { note in
                guard let from = note.userInfo?["from"] as? String,
                      let to = note.userInfo?["to"] as? String else { return }
                exercises.remap(from: from, to: to)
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
                Label("No connection", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await appState.bootstrap() } }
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
                        Label("Live", systemImage: "record.circle.fill")
                    } else {
                        Label("Today", systemImage: "house")
                    }
                }
                .badge(liveActive ? Text(verbatim: "●") : nil)
                .tag(Tab.today)
            WorkoutsView()
                .outboxBadge()
                .tabItem { Label("Workouts", systemImage: "dumbbell") }
                .tag(Tab.workouts)
            CalendarView()
                .outboxBadge()
                .tabItem { Label("Calendar", systemImage: "calendar") }
                .tag(Tab.calendar)
            BodyView()
                .outboxBadge()
                .tabItem { Label("Body", systemImage: "figure.arms.open") }
                .tag(Tab.body)
            ProfileView()
                .outboxBadge()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
        }
        .sheet(isPresented: $whatsNew.showSheet) {
            WhatsNewSheet(items: whatsNew.highlights)
        }
        .sheet(
            isPresented: Binding(
                get: { outbox.reviewingFailed },
                set: { outbox.reviewingFailed = $0 }
            )
        ) {
            FailedChangesSheet()
        }
        .alert(
            "A change was not saved",
            isPresented: Binding(
                get: { outbox.rejectedMessage != nil },
                set: { if !$0 { outbox.rejectedMessage = nil } }
            )
        ) {
            if !outbox.failed.isEmpty {
                Button("Review") { outbox.reviewingFailed = true }
            }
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
            live.exerciseLookup = { [exercises] id in exercises.byId[id] }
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
