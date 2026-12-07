import Foundation

/// Typed endpoints. Paths mirror `server/routes/*.ts` of the web app.
extension APIClient {
    func cacheKey(_ name: String, person: String? = nil) -> DiskCache.Key? {
        guard let userId = DiskCache.currentUserId() else { return nil }
        return DiskCache.Key(userId: userId, personId: person, name: name)
    }

    // MARK: Health + auth

    func authSession() async throws -> AuthSession { try await get("/auth/session", cache: cacheKey("session")) }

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

    func deleteAccount() async throws {
        try await sendNoContent("DELETE", "/auth/account", body: ["confirm": true])
    }

    // MARK: People + profile

    func people() async throws -> [Person] { try await get("/people", cache: cacheKey("people")) }

    func personPath(_ id: String) -> String { "/people/\(seg(id))" }

    func settings(person id: String) async throws -> UserSettings {
        try await get(personPath(id) + "/settings", cache: cacheKey("settings", person: id))
    }

    func saveSettings(_ settings: UserSettings, person id: String) async throws {
        let body = try encodeBody(settings)
        let sent = try await writeOrQueue(
            "PUT", personPath(id) + "/settings", body: body, kind: .profile, key: "settings", person: id
        )
        if sent != nil {
            invalidate(["settings"], person: id)
        } else {
            OptimisticCache.settings(body, person: id)
        }
    }

    func categories(person id: String) async throws -> [ActivityCategory] {
        try await get(personPath(id) + "/categories", cache: cacheKey("categories", person: id))
    }
}
