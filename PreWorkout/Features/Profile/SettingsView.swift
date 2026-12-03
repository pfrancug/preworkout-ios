import SwiftUI

/// Settings hub: preferences (how the app behaves) apart from general settings (account, info, about).
struct SettingsView: View {
    @State private var whatsNew = WhatsNewStore.shared

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    PreferencesView()
                } label: {
                    IconRow("Preferencje", icon: "slider.horizontal.3")
                }
                NavigationLink {
                    GeneralSettingsView()
                } label: {
                    IconRow("Ogólne", icon: "gearshape", badge: whatsNew.hasUnseen)
                }
            } footer: {
                Text("Preferencje: język, trening na żywo, ekran i bateria. Ogólne: konto, Apple Health, informacje o aplikacji.")
            }
        }
        .navigationTitle("Ustawienia")
        .navigationBarTitleDisplayMode(.inline)
    }
}
