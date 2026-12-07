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
                    IconRow("Preferences", icon: "slider.horizontal.3")
                }
                NavigationLink {
                    GeneralSettingsView()
                } label: {
                    IconRow("General", icon: "gearshape", badge: whatsNew.hasUnseen)
                }
            } footer: {
                Text("Preferences: language, live workout, screen and battery. General: account, Apple Health, app info.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
