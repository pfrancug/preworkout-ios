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
    @State private var healthSync = HealthSync.shared
    @AppStorage("diagnosticsEnabled") private var diagnosticsEnabled = true

    var body: some View {
        Form {
            accountSection
            healthSection
            diagnosticsSection
            appSection
            logoutSection
            deleteSection
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Sign out?", isPresented: $confirmLogout) {
            Button("Sign out", role: .destructive) { Task { await appState.logout() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete account?", isPresented: $confirmDelete) {
            Button("Delete permanently", role: .destructive) { Task { await deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All your data will be permanently deleted. This cannot be undone.")
        }
        .alert("Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            if let error { Text(error) }
        }
    }

    @ViewBuilder private var accountSection: some View {
        if let account = appState.account {
            Section {
                if let email = account.email, !email.isEmpty {
                    LabeledContent("Email", value: email)
                } else if !account.name.isEmpty {
                    LabeledContent("common.name", value: account.name)
                }

                if account.appleLinked {
                    Label("Connected with Apple ID", systemImage: "checkmark.circle.fill")
                } else {
                    Button {
                        Task { await linkWithApple() }
                    } label: {
                        HStack {
                            Text("Link with Apple")
                            if busy {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(busy)
                }
            } header: {
                Text("Account")
            } footer: {
                if linkedFeedback {
                    Text("Account linked with Apple ID.")
                } else if !account.appleLinked {
                    Text("Link this account with your Apple ID to sign in with Apple.")
                }
            }
        }
    }

    @ViewBuilder private var healthSection: some View {
        if HealthWeightSync.isAvailable {
            Section {
                if healthSync.isConnected {
                    LabeledContent {
                        Text("Connected").foregroundStyle(.secondary)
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
                        IconRow("Connect to Apple Health", icon: "heart")
                    }
                    .disabled(health.busy)
                }
                if let message = healthSync.lastError {
                    ErrorText(message: message)
                }
            } header: {
                Text("Apple Health")
            } footer: {
                Text("Weight, calories, macros, steps and workouts sync with Apple Health both ways, automatically. Synced data is stored in your PreWorkout account; apps you connect to the account, such as AI assistants, can read it. It is not used for advertising.")
            }
        }
    }

    private var diagnosticsSection: some View {
        Section {
            Toggle("Share diagnostics", isOn: $diagnosticsEnabled)
        } footer: {
            Text("Crash reports and anonymous usage statistics help fix problems in the app.")
        }
    }

    private var appSection: some View {
        Section {
            NavigationLink {
                WhatsNewView()
            } label: {
                IconRow("What's new", icon: "sparkles", badge: whatsNew.hasUnseen)
            }
            LabeledContent("Server", value: ServerConfig.baseURL?.host() ?? "–")
            LabeledContent("Version", value: version)
            if let privacy = URL(string: "https://preworkout.fit/privacy") {
                Link("Privacy Policy", destination: privacy)
            }
            if let support = URL(string: "https://preworkout.fit/support") {
                Link("Support", destination: support)
            }
        } header: {
            Text("App")
        }
    }

    private var logoutSection: some View {
        Section {
            Button("Sign out", role: .destructive) { confirmLogout = true }
                .disabled(busy)
        }
    }

    @ViewBuilder private var deleteSection: some View {
        if let account = appState.account {
            Section {
                Button("Delete account", role: .destructive) { confirmDelete = true }
                    .disabled(busy || account.isAdmin)
            } footer: {
                if account.isAdmin {
                    Text("The owner account holds the original data and cannot be deleted.")
                } else {
                    Text("Permanently deletes your account along with all profiles, logs and custom exercises.")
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
                    error = String(localized: "This Apple ID is already used by another account.")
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
            // Apple accounts confirm again: the server needs a fresh code to revoke the sign-in.
            var authorizationCode: String?
            if appState.account?.appleLinked == true {
                guard let payload = try await appleRunner.authorize() else { return }
                authorizationCode = payload.authorizationCode
            }
            try await appState.deleteAccount(authorizationCode: authorizationCode)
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
