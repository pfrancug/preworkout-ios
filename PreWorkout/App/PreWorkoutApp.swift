import SwiftUI
import UIKit

@main
struct PreWorkoutApp: App {
    init() {
        #if DEBUG
        DemoMode.prepare()
        #endif
        SentryBootstrap.start()
        Analytics.start()
        // Every launch opens on the Today tab (the tab is remembered only while the app runs).
        UserDefaults.standard.removeObject(forKey: "preworkout.tab")
        // Health background delivery wakes the app; observers must exist right after launch.
        HealthSync.shared.startObservers()
    }

    @State private var appState = AppState()
    @State private var exercises = ExerciseStore()
    @State private var live = LiveStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(HealthLifecycle())
                .environment(appState)
                .environment(exercises)
                .environment(live)
                .preferredColorScheme(.dark)
                .background(Color.black.ignoresSafeArea())
                .background(WindowBackground())
                .task {
                    live.setAppActive(scenePhase == .active)
                    Outbox.shared.start()
                    await appState.bootstrap()
                }
        }
        .backgroundTask(.appRefresh(HealthSync.refreshTaskId)) {
            await HealthSync.shared.backgroundRefresh()
        }
        .onChange(of: scenePhase) { _, phase in
            live.setAppActive(phase == .active)
            if phase == .active {
                Outbox.shared.flush()
                Task {
                    // Newly allowed types need a sync that starts after the answer.
                    let asked = await HealthSync.shared.requestNewTypesIfNeeded()
                    await HealthSync.shared.sync(reason: asked ? "connect" : "foreground")
                }
            } else if phase == .background {
                HealthSync.scheduleRefresh()
            }
        }
    }
}

/// Starts Health syncs that follow the session and the offline queue.
private struct HealthLifecycle: ViewModifier {
    @Environment(AppState.self) private var appState
    @State private var outbox = Outbox.shared

    func body(content: Content) -> some View {
        content
            // At launch and after every sign-in, once the account owner is known.
            .onChange(of: appState.phase, initial: true) { _, phase in
                guard phase == .ready else { return }
                Task { await HealthSync.shared.sync(reason: "launch") }
            }
            // Remembers when offline workouts were saved, before the queue is sent.
            .onChange(of: outbox.pending) { _, _ in
                guard let person = HealthSync.syncPersonId() else { return }
                HealthWorkoutTimes.capture(outbox.items, person: person)
            }
            .onReceive(NotificationCenter.default.publisher(for: .outboxFlushed)) { _ in
                Task { await HealthSync.shared.syncAfterOutbox() }
            }
    }
}

/// Makes the UIKit window black so a light-mode system never flashes white behind SwiftUI.
private struct WindowBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        DispatchQueue.main.async { view.window?.backgroundColor = .black }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.window?.backgroundColor = .black
    }
}
