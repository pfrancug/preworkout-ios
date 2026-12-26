import SwiftUI
import UIKit

/// How the app behaves: language, live workout defaults, feedback, screen and battery.
struct PreferencesView: View {
    @Environment(LiveStore.self) private var live
    @AppStorage(AppSettings.batterySaverKey) private var batterySaver = true
    @AppStorage(AppSettings.keepScreenOnKey) private var keepScreenOn = true
    @AppStorage(AppSettings.showLastTimeKey) private var showLastTime = true
    @AppStorage(AppSettings.healthPriorityKey) private var healthPriority: HealthPriority = .keepBoth
    @State private var healthSync = HealthSync.shared

    var body: some View {
        @Bindable var store = live
        Form {
            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    LabeledContent("Language") {
                        HStack(spacing: 4) {
                            Text(currentLanguage)
                            Image(systemName: "arrow.up.forward.app")
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
            } footer: {
                Text("Change the language in iOS Settings › PreWorkout › Language.")
            }

            Section {
                Picker("Default timer mode", selection: $store.defaultTimerMode) {
                    ForEach(TimedSetMode.allCases) { mode in
                        Text(verbatim: mode.title).tag(mode)
                    }
                }
                Picker("Default rest", selection: $store.defaultRest) {
                    ForEach(restPresets(including: store.defaultRest), id: \.self) { sec in
                        Text(verbatim: Clock.text(Double(sec))).tag(sec)
                    }
                }
                Toggle("Haptics", isOn: $store.haptics)
                Toggle("Sound", isOn: $store.sound)
            } header: {
                Text("Live workout")
            } footer: {
                Text("The timer mode is used when an exercise does not have a remembered mode yet.")
            }

            Section {
                Toggle("Show last time", isOn: $showLastTime)
            } footer: {
                Text("During a workout, shows what you did for the exercise last time and fills it in.")
            }

            Section {
                Toggle("Battery saver", isOn: $batterySaver)
            } footer: {
                Text("During a workout, the background fades to black and the gradient turns off.")
            }

            Section {
                Toggle("Keep screen on during workout", isOn: $keepScreenOn)
            } footer: {
                Text("The screen stays on while a workout is in progress and the app is in the foreground.")
            }
            .onChange(of: keepScreenOn) { _, _ in live.refreshIdleTimer() }

            if HealthSync.isAvailable {
                healthSection
            }
        }
        .navigationTitle("Preferences")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var healthSection: some View {
        Section {
            Picker("Data source priority", selection: $healthPriority) {
                ForEach(HealthPriority.allCases) { priority in
                    Text(verbatim: priority.title).tag(priority)
                }
            }
            Button {
                Task { await healthSync.sync(reason: "manual") }
            } label: {
                HStack {
                    Text("Sync now")
                    Spacer()
                    if healthSync.busy {
                        ProgressView()
                    } else if let last = healthSync.lastSync {
                        Text(verbatim: last.formatted(date: .abbreviated, time: .shortened))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(healthSync.busy || !healthSync.isConnected)
        } header: {
            Text("Apple Health")
        } footer: {
            Text("When weight, calories or macros in PreWorkout and Health differ on the same day: Health – Health values overwrite PreWorkout. PreWorkout – PreWorkout replaces or deletes its own entries in Health. Keep both – both values are stored and the day gets a conflict icon. Entries from other apps in Health can't be changed or deleted.")
        }
        .onChange(of: healthPriority) { _, _ in
            Task { await healthSync.sync(reason: "priority") }
        }
    }

    private func restPresets(including current: Int) -> [Int] {
        Array(Set([30, 45, 60, 75, 90, 120, 150, 180, 240, 300, current])).sorted()
    }

    private var currentLanguage: String {
        let code = Bundle.main.preferredLocalizations.first ?? "pl"
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }
}
