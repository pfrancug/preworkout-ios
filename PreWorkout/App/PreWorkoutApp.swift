import SwiftUI
import UIKit

@main
struct PreWorkoutApp: App {
    init() {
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
                    await HealthSync.shared.sync(reason: "launch")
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
                    await HealthSync.shared.requestNewTypesIfNeeded()
                    await HealthSync.shared.sync(reason: "foreground")
                }
            } else if phase == .background {
                HealthSync.scheduleRefresh()
            }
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
