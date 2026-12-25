import AuthenticationServices
import SwiftUI

struct LoginView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @State private var server = ServerConfig.baseURL?.absoluteString ?? ""
    @State private var pendingNonce: String?
    @State private var busy = false
    @State private var error: String?
    @ScaledMetric(relativeTo: .largeTitle) private var brandIconSize: CGFloat = 40

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                brand
                features
                    .padding(.top, 36)
                Spacer(minLength: 24)
                if ServerConfig.bundledURL == nil {
                    serverField
                        .padding(.bottom, 16)
                }
                appleButton
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.top, 10)
                }
                Text("Sign in with Apple only. Your workouts stay on your account.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
                if let privacy = URL(string: "https://preworkout.fit/privacy") {
                    Link("Privacy Policy", destination: privacy)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)
        }
        .overlay {
            if busy { ProgressView().controlSize(.large) }
        }
        .disabled(busy)
        .onAppear {
            Analytics.send("Onboarding.stepViewed", ["step": "signIn"])
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [
                Color(red: 0.07, green: 0.08, blue: 0.10),
                Color(red: 0.10, green: 0.12, blue: 0.09),
                Color(red: 0.06, green: 0.07, blue: 0.08),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var brand: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LV.ember.opacity(0.16))
                    .frame(width: 96, height: 96)
                Image(systemName: "dumbbell.fill")
                    .font(.system(size: brandIconSize, weight: .bold))
                    .foregroundStyle(LV.ember)
            }
            .accessibilityHidden(true)
            Text("PreWorkout")
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .foregroundStyle(.white)
            Text("Live workouts. Progress in one place.")
                .font(.system(.body, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 16) {
            feature("timer", String(localized: "Live workout"), String(localized: "A timer, rest and set logging without leaving the exercise"))
            feature("square.stack.3d.up", String(localized: "Exercises and sessions"), String(localized: "A library, supersets, combos and timed blocks"))
            feature("chart.line.uptrend.xyaxis", String(localized: "Calories and weight"), String(localized: "Calculator, daily goal and a history that follows you"))
        }
    }

    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(LV.ember)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.callout, weight: .semibold)).foregroundStyle(.white)
                Text(detail).font(.system(.subheadline)).foregroundStyle(.white.opacity(0.62))
            }
        }
    }

    private var serverField: some View {
        TextField("https://…", text: $server)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(.white)
            .padding(12)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var appleButton: some View {
        SignInWithAppleButton(.signIn) { request in
            configureAppleRequest(request)
        } onCompletion: { result in
            handleAppleResult(result)
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func applyServerURL() -> Bool {
        guard let url = ServerConfig.parseOverride(server) else {
            error = String(localized: "Enter the server address (https://…).")
            return false
        }
        ServerConfig.setOverride(url == ServerConfig.bundledURL ? nil : url)
        return true
    }

    private func configureAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        error = nil
        do {
            let nonce = try AppleNonce.random()
            pendingNonce = nonce
            request.requestedScopes = [.fullName, .email]
            request.nonce = AppleNonce.sha256(nonce)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func handleAppleResult(_ result: Result<ASAuthorization, Error>) {
        let nonce = pendingNonce
        pendingNonce = nil

        switch result {
        case .failure(let err):
            if let authError = err as? ASAuthorizationError, authError.code == .canceled {
                return
            }
            error = err.localizedDescription
        case .success(let authorization):
            guard applyServerURL() else { return }
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let nonce else {
                error = AppleAuthError.missingToken.localizedDescription
                return
            }
            let payload: AppleCredentialPayload
            do {
                payload = try AppleCredentialPayload(credential: credential, nonce: nonce)
            } catch {
                self.error = error.localizedDescription
                return
            }
            busy = true
            error = nil
            Task {
                defer { busy = false }
                do {
                    try await appState.signInWithApple(payload)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
