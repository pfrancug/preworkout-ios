import Foundation

/// Typed endpoints. Paths mirror `server/routes/*.ts` of the web app.
extension APIClient {
    func cacheKey(_ name: String, person: String? = nil) -> DiskCache.Key? {
        guard let userId = DiskCache.currentUserId() else { return nil }
        return DiskCache.Key(userId: userId, personId: person, name: name)
    }

    // MARK: Health + auth

    func authSession() async throws -> AuthSession {
        // A cached session counts only while the phone still holds its token.
        let signedIn = try KeychainToken.read() != nil
        return try await get("/auth/session", cache: signedIn ? cacheKey("session") : nil)
    }

    func logout() async throws { try await sendNoContent("POST", "/auth/logout") }

    func appleNative(
        identityToken: String,
        authorizationCode: String?,
        nonce: String?,
        fullName: String?,
        link: Bool
    ) async throws -> AppleAuthResponse {
        struct Body: Encodable {
            let identityToken: String
            let authorizationCode: String?
            let nonce: String?
            let fullName: String?
            let link: Bool
        }
        return try await send(
            "POST",
            "/auth/apple/native",
            body: Body(
                identityToken: identityToken,
                authorizationCode: authorizationCode,
                nonce: nonce,
                fullName: fullName,
                link: link
            )
        )
    }

    /// `authorizationCode`: a fresh Apple code, with which the server revokes the Apple sign-in.
    func deleteAccount(authorizationCode: String? = nil) async throws {
        struct Body: Encodable {
            let confirm: Bool
            let authorizationCode: String?
        }
        try await sendNoContent(
            "DELETE", "/auth/account", body: Body(confirm: true, authorizationCode: authorizationCode)
        )
    }

    // MARK: People + profile

    func people() async throws -> [Person] { try await get("/people", cache: cacheKey("people")) }

    func personPath(_ id: String) -> String { "/people/\(seg(id))" }

    func settings(person id: String) async throws -> UserSettings {
        try await get(personPath(id) + "/settings", cache: cacheKey("settings", person: id))
    }

    func saveSettings(_ settings: UserSettings, person id: String) async throws {
        let body = try encodeBody(settings)
        _ = try await writeOrQueue(
            "PUT", personPath(id) + "/settings", body: body, kind: .profile, key: "settings", person: id
        )
    }

    /// Changes some profile fields and keeps the rest. The API replaces the whole profile, so
    /// `change` runs on the newest version (with edits still waiting to sync), not on a screen's copy.
    @discardableResult
    func updateSettings(
        person id: String, _ change: @Sendable (inout UserSettings) -> Void
    ) async throws -> UserSettings {
        var latest = try await settings(person: id)
        change(&latest)
        try await saveSettings(latest, person: id)
        return latest
    }

    func categories(person id: String) async throws -> [ActivityCategory] {
        try await activityCategories(person: id)
    }
}
