import SwiftUI
import UIKit

@main
struct PreWorkoutApp: App {
    init() {
        SentryBootstrap.start()
        Analytics.start()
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
                }
        }
        .onChange(of: scenePhase) { _, phase in
            live.setAppActive(phase == .active)
            if phase == .active {
                Outbox.shared.flush()
                Task { await HealthWeightSync.shared.resumeIfNeeded(person: appState.activePersonId) }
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
