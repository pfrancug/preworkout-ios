import Foundation
import Observation

/// Global app state: sign-in status, account, people and the active person.
@MainActor
@Observable
final class AppState {
    enum Phase: Equatable {
        case checking
        case needsLogin
        case ready
        case offline(String)
    }

    private(set) var phase: Phase = .checking
    private(set) var account: Account?
    private(set) var people: [Person] = []
    /// Incremented after account deletion so stores drop local preferences too.
    private(set) var accountDeletedCount = 0

    var activePersonId: String {
        didSet {
            if activePersonId.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.activePersonKey)
            } else {
                UserDefaults.standard.set(activePersonId, forKey: Self.activePersonKey)
            }
        }
    }

    var activePerson: Person? { people.first { $0.id == activePersonId } }

    private static let activePersonKey = "preworkout.activePersonId"
    private let api: APIClient
    /// Changes with every sign-in and sign-out: answers to older requests are ignored.
    private var sessionEpoch = 0

    init(api: APIClient = .shared) {
        self.api = api
        activePersonId = UserDefaults.standard.string(forKey: Self.activePersonKey) ?? ""
        NotificationCenter.default.addObserver(
            forName: .apiUnauthorized, object: nil, queue: .main
        ) { [weak self] note in
            let refused = note.userInfo?["token"] as? String
            Task { @MainActor in self?.sessionExpired(refused: refused) }
        }
    }

    /// `refused`: the token the server did not accept. A late answer to a request of the
    /// previous session must not sign the new one out.
    private func sessionExpired(refused: String?) {
        guard let current = try? KeychainToken.read() else {
            // No token left, or the Keychain is locked (then the token may still be good).
            if refused == nil, phase == .ready { endSession() }
            return
        }
        if current == refused { endSession() }
    }

    /// Asks for a new sign-in. Cached data and queued writes stay for the same account.
    private func endSession() {
        sessionEpoch += 1
        KeychainToken.clear()
        Outbox.shared.detach()
        HealthSync.shared.bind(userId: nil)
        account = nil
        phase = .needsLogin
    }

    func bootstrap() async {
        guard ServerConfig.baseURL != nil else {
            phase = .needsLogin
            return
        }
        if hydrateFromCache() {
            phase = .ready
            Task { await refreshFromNetwork(showErrors: false) }
            return
        }
        phase = .checking
        await refreshFromNetwork(showErrors: true)
    }

    /// Instant launch: cached session + people for the last signed-in user.
    @discardableResult
    private func hydrateFromCache() -> Bool {
        guard KeychainToken.get() != nil,
              let userId = DiskCache.currentUserId(),
              let session: AuthSession = DiskCache.read(.init(userId: userId, personId: nil, name: "session")),
              session.authenticated,
              let cachedPeople: [Person] = DiskCache.read(.init(userId: userId, personId: nil, name: "people"))
        else { return false }
        account = session.user
        HealthSync.shared.bind(userId: userId)
        people = cachedPeople
        if !people.contains(where: { $0.id == activePersonId }) {
            activePersonId = people.first(where: \.isOwner)?.id ?? people.first?.id ?? ""
        }
        return true
    }

    private func refreshFromNetwork(showErrors: Bool) async {
        let epoch = sessionEpoch
        do {
            let session = try await api.authSession()
            guard epoch == sessionEpoch else { return }
            if session.required && !session.authenticated {
                endSession()
                DiskCache.clearAll()
                account = nil
                people = []
                phase = .needsLogin
                return
            }
            if let user = session.user {
                DiskCache.setCurrentUser(user.id)
                HealthSync.shared.bind(userId: user.id)
            }
            Outbox.shared.flush()
            account = session.user
            try await loadPeople()
            guard epoch == sessionEpoch else { return }
            phase = .ready
        } catch {
            guard epoch == sessionEpoch else { return }
            if showErrors && phase != .ready {
                phase = .offline(error.localizedDescription)
            }
        }
    }

    func signInWithApple(_ payload: AppleCredentialPayload) async throws {
        let response = try await api.appleNative(
            identityToken: payload.identityToken,
            authorizationCode: payload.authorizationCode,
            nonce: payload.nonce,
            fullName: payload.fullName,
            link: false
        )
        // Nothing changes when the token cannot be stored.
        try KeychainToken.set(response.token)
        sessionEpoch += 1
        Outbox.shared.detach()
        DiskCache.clearAll()
        DiskCache.setCurrentUser(response.user.id)
        cacheSession(response.user)
        HealthSync.shared.bind(userId: response.user.id)
        Outbox.shared.flush()
        account = response.user
        activePersonId = ""
        categories = []
        categoriesPersonId = nil
        try await loadPeople()
        phase = .ready
        Analytics.send("SignIn.completed")
    }

    /// Lets the next launch start without a connection.
    private func cacheSession(_ user: Account) {
        DiskCache.write(
            .init(userId: user.id, personId: nil, name: "session"), etag: nil,
            value: AuthSession(required: true, authenticated: true, user: user)
        )
    }

    func linkApple(_ payload: AppleCredentialPayload) async throws {
        let response = try await api.appleNative(
            identityToken: payload.identityToken,
            authorizationCode: payload.authorizationCode,
            nonce: payload.nonce,
            fullName: payload.fullName,
            link: true
        )
        try KeychainToken.set(response.token)
        cacheSession(response.user)
        account = response.user
        try? await loadPeople()
    }

    func logout() async {
        try? await api.logout()
        clearLocalSession(wipeUserDefaults: false)
        phase = .needsLogin
    }

    /// `authorizationCode`: from a fresh Sign in with Apple, so the server can revoke it.
    func deleteAccount(authorizationCode: String? = nil) async throws {
        try await api.deleteAccount(authorizationCode: authorizationCode)
        clearLocalSession(wipeUserDefaults: true)
        accountDeletedCount += 1
        phase = .needsLogin
    }

    private func clearLocalSession(wipeUserDefaults: Bool) {
        sessionEpoch += 1
        let userId = account?.id ?? DiskCache.currentUserId()
        // Stops the flush first; the queue file stays for the next sign-in of this account.
        Outbox.shared.detach()
        HealthSync.shared.bind(userId: nil)
        KeychainToken.clear()
        account = nil
        people = []
        categories = []
        categoriesPersonId = nil
        activePersonId = ""
        DiskCache.clearAll()
        if wipeUserDefaults {
            Self.wipeUserDefaults()
            LiveStore.deleteAllLocalSessions()
            if let userId { Outbox.shared.discardAll(userId: userId) }
        }
    }

    /// Everything but the diagnostics choice: a missing value means on, so an opt-out
    /// must survive (in one step, because Sentry and analytics follow every change).
    private static func wipeUserDefaults() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        let defaults = UserDefaults.standard
        var kept: [String: Any] = [:]
        if let choice = defaults.object(forKey: Diagnostics.enabledKey) { kept[Diagnostics.enabledKey] = choice }
        defaults.setPersistentDomain(kept, forName: domain)
    }

    /// Activity categories of the active person (workout category picker).
    private(set) var categories: [ActivityCategory] = []
    private var categoriesPersonId: String?

    func loadCategoriesIfNeeded() async {
        guard !activePersonId.isEmpty else { return }
        let personId = activePersonId
        if categoriesPersonId != personId, let cached: [ActivityCategory] = DiskCache.read("categories", person: personId) {
            categories = cached
            categoriesPersonId = personId
        }
        let epoch = sessionEpoch
        if let list = try? await api.categories(person: personId),
           epoch == sessionEpoch, personId == activePersonId {
            categories = list
            categoriesPersonId = personId
        }
    }

    func category(_ id: String?) -> ActivityCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    func loadPeople() async throws {
        let epoch = sessionEpoch
        let list = try await api.people()
        guard epoch == sessionEpoch else { return }
        people = list
        if !people.contains(where: { $0.id == activePersonId }) {
            activePersonId = people.first(where: \.isOwner)?.id ?? people.first?.id ?? ""
        }
    }
}
