import SwiftUI
import UIKit

/// General settings: account, Apple Health, info, version, sign-out, account deletion.
struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var whatsNew = WhatsNewStore.shared
    @State private var health = HealthWeightSync.shared
    @State private var confirmLogout = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var linkedFeedback = false
    @State private var error: String?
    @State private var appleRunner = AppleSignInRunner()

    var body: some View {
        Form {
            accountSection
            healthSection
            appSection
            logoutSection
            deleteSection
        }
        .navigationTitle("Ogólne")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Wylogować się?", isPresented: $confirmLogout) {
            Button("Wyloguj", role: .destructive) { Task { await appState.logout() } }
            Button("Anuluj", role: .cancel) {}
        }
        .alert("Usunąć konto?", isPresented: $confirmDelete) {
            Button("Usuń trwale", role: .destructive) { Task { await deleteAccount() } }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Wszystkie Twoje dane zostaną trwale usunięte. Tej operacji nie można cofnąć.")
        }
        .alert("Błąd", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            if let error { Text(error) }
        }
    }

    @ViewBuilder private var accountSection: some View {
        if let account = appState.account {
            Section {
                if let email = account.email, !email.isEmpty {
                    LabeledContent("E-mail", value: email)
                } else if !account.name.isEmpty {
                    LabeledContent("Nazwa", value: account.name)
                }

                if account.appleLinked {
                    Label("Połączono z Apple ID", systemImage: "checkmark.circle.fill")
                } else {
                    Button {
                        Task { await linkWithApple() }
                    } label: {
                        HStack {
                            Text("Powiąż z Apple")
                            if busy {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(busy)
                }
            } header: {
                Text("Konto")
            } footer: {
                if linkedFeedback {
                    Text("Powiązano konto z Apple ID.")
                } else if !account.appleLinked {
                    Text("Powiąż konto z Apple ID, aby logować się przez Apple.")
                }
            }
        }
    }

    @ViewBuilder private var healthSection: some View {
        if HealthWeightSync.isAvailable {
            Section {
                if health.canShare {
                    LabeledContent {
                        Text("Połączono").foregroundStyle(.secondary)
                    } label: {
                        IconLabel("Apple Health", icon: "heart")
                    }
                } else {
                    Button {
                        Task {
                            _ = await HealthSync.shared.requestAccess()
                            await HealthSync.shared.sync(reason: "connect")
                        }
                    } label: {
                        IconRow("Połącz z Apple Health", icon: "heart")
                    }
                    .disabled(health.busy)
                }
            } header: {
                Text("Apple Health")
            } footer: {
                Text("Waga, kalorie, makro, kroki i treningi synchronizują się z Apple Health w obie strony, automatycznie. Dane z Apple Health nie są nikomu udostępniane i nie służą do reklam.")
            }
        }
    }

    private var appSection: some View {
        Section {
            NavigationLink {
                WhatsNewView()
            } label: {
                IconRow("Co nowego", icon: "sparkles", badge: whatsNew.hasUnseen)
            }
            LabeledContent("Serwer", value: ServerConfig.baseURL?.host() ?? "–")
            LabeledContent("Wersja", value: version)
            if let privacy = URL(string: "https://preworkout.fit/privacy") {
                Link("Polityka prywatności", destination: privacy)
            }
            if let support = URL(string: "https://preworkout.fit/support") {
                Link("Wsparcie", destination: support)
            }
        } header: {
            Text("Aplikacja")
        }
    }

    private var logoutSection: some View {
        Section {
            Button("Wyloguj", role: .destructive) { confirmLogout = true }
                .disabled(busy)
        }
    }

    @ViewBuilder private var deleteSection: some View {
        if let account = appState.account {
            Section {
                Button("Usuń konto", role: .destructive) { confirmDelete = true }
                    .disabled(busy || account.isAdmin)
            } footer: {
                if account.isAdmin {
                    Text("Konto właściciela zawiera pierwotne dane i nie można go usunąć.")
                } else {
                    Text("Trwale usuwa konto razem ze wszystkimi profilami, wpisami i własnymi ćwiczeniami.")
                }
            }
        }
    }

    private func linkWithApple() async {
        busy = true
        defer { busy = false }
        do {
            guard let payload = try await appleRunner.authorize() else { return }
            try await appState.linkApple(payload)
            linkedFeedback = true
        } catch let apiError as APIError {
            if case .http(let status, let message) = apiError {
                if status == 409 || message == "apple_in_use" {
                    error = String(localized: "To Apple ID jest już używane przez inne konto.")
                } else {
                    error = message
                }
            } else {
                error = apiError.localizedDescription
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteAccount() async {
        busy = true
        defer { busy = false }
        do {
            try await appState.deleteAccount()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
