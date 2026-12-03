import SwiftUI
import UIKit

/// How the app behaves: language, live workout defaults, feedback, screen and battery.
struct PreferencesView: View {
    @Environment(LiveStore.self) private var live
    @AppStorage(AppSettings.batterySaverKey) private var batterySaver = true
    @AppStorage(AppSettings.keepScreenOnKey) private var keepScreenOn = true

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
        }
        .navigationTitle("Preferencje")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func restPresets(including current: Int) -> [Int] {
        Array(Set([30, 45, 60, 75, 90, 120, 150, 180, 240, 300, current])).sorted()
    }

    private var currentLanguage: String {
        let code = Bundle.main.preferredLocalizations.first ?? "pl"
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }
}
