import SwiftUI
import UIKit

/// How the app behaves: language, live workout defaults, feedback, screen and battery.
struct PreferencesView: View {
    @Environment(LiveStore.self) private var live
    @AppStorage(AppSettings.batterySaverKey) private var batterySaver = true
    @AppStorage(AppSettings.keepScreenOnKey) private var keepScreenOn = true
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
                    LabeledContent("Język") {
                        HStack(spacing: 4) {
                            Text(currentLanguage)
                            Image(systemName: "arrow.up.forward.app")
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
            } footer: {
                Text("Język zmienisz w Ustawieniach iOS › PreWorkout › Język.")
            }

            Section {
                Picker("Domyślny tryb timera", selection: $store.defaultTimerMode) {
                    ForEach(TimedSetMode.allCases) { mode in
                        Text(verbatim: mode.title).tag(mode)
                    }
                }
                Picker("Domyślna przerwa", selection: $store.defaultRest) {
                    ForEach(restPresets(including: store.defaultRest), id: \.self) { sec in
                        Text(verbatim: Clock.text(Double(sec))).tag(sec)
                    }
                }
                Toggle("Wibracje", isOn: $store.haptics)
                Toggle("Dźwięk", isOn: $store.sound)
            } header: {
                Text("Trening na żywo")
            } footer: {
                Text("Tryb timera jest używany, gdy ćwiczenie nie ma jeszcze zapamiętanego trybu.")
            }

            Section {
                Toggle("Oszczędzanie baterii", isOn: $batterySaver)
            } footer: {
                Text("Podczas treningu tło płynnie zmienia się na czarne, bez gradientu.")
            }

            Section {
                Toggle("Nie usypiaj ekranu podczas treningu", isOn: $keepScreenOn)
            } footer: {
                Text("Ekran zostaje włączony, dopóki trening trwa i aplikacja jest na pierwszym planie.")
            }
            .onChange(of: keepScreenOn) { _, _ in live.refreshIdleTimer() }

            if HealthSync.isAvailable {
                healthSection
            }
        }
        .navigationTitle("Preferencje")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var healthSection: some View {
        Section {
            Picker("Pierwszeństwo danych", selection: $healthPriority) {
                ForEach(HealthPriority.allCases) { priority in
                    Text(verbatim: priority.title).tag(priority)
                }
            }
            Button {
                Task { await healthSync.sync(reason: "manual") }
            } label: {
                HStack {
                    Text("Synchronizuj teraz")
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
            Text("Gdy waga, kalorie lub makro w PreWorkout i Health różnią się tego samego dnia: Health – wartości z Health nadpisują PreWorkout. PreWorkout – PreWorkout zastępuje lub usuwa własne wpisy w Health. Zachowaj oba – zapisujemy obie wartości, a dzień dostaje ikonę konfliktu. Wpisów innych aplikacji w Health nie możemy zmienić ani usunąć.")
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
