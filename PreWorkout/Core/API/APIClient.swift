import Foundation

extension Notification.Name {
    /// Posted when the server answers 401 outside `/auth/*` (session expired).
    /// userInfo "token": the token that was refused.
    static let apiUnauthorized = Notification.Name("preworkout.apiUnauthorized")
}

enum APIError: LocalizedError {
    case unauthorized
    case http(status: Int, message: String)
    case invalidResponse
    case decoding(String)
    case noServer

    var errorDescription: String? {
        switch self {
        case .unauthorized: return String(localized: "Session expired, please sign in again.")
        case .http(let status, let message): return Self.safeMessage(status: status, message: message)
        case .invalidResponse: return String(localized: "Invalid server response.")
        case .decoding: return UserMessage.unreadableData
        case .noServer: return String(localized: "Enter the server address.")
        }
    }

    /// 503 / 5xx / timeout / rate-limit: the client should retry or queue.
    static func isTransientStatus(_ status: Int) -> Bool {
        status >= 500 || status == 408 || status == 425 || status == 429
    }

    /// Raw Turso / libsql / socket text must never be shown in the UI.
    static func looksLikeDriverMessage(_ message: String) -> Bool {
        message.range(
            of: #"Hrana|SQLITE_|libsql|ECONNRESET|ECONNREFUSED|ETIMEDOUT|connection closed|fetch failed|IncompleteMessage|HttpDispatch|socket hang up"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func safeMessage(status: Int, message: String) -> String {
        if isTransientStatus(status) || looksLikeDriverMessage(message) {
            return String(localized: "The server is temporarily unavailable. Try again shortly.")
        }
        // Plain "not found"/"forbidden" texts help nobody; 400 and 409 explain what is wrong.
        switch status {
        case 403: return String(localized: "You don't have access to this.")
        case 404: return String(localized: "This item is no longer on the server.")
        case 413: return String(localized: "This is too large to save.")
        default: return UserMessage.validation(message) ?? message
        }
    }
}

private struct ErrorBody: Decodable { let error: String? }
private struct Empty: Encodable {}

/// JSON client for the PreWorkout Hono API (`/api/v1/*`, decision B: path versioning).
/// Auth = Keychain Bearer token from Sign in with Apple (`POST /api/v1/auth/apple/native`) only;
/// no cookies are stored or sent.
///
/// Concurrency audit (S6): `URLSession` is thread-safe and `SharedRequests` locks
/// its own state; there is no other stored state, which is what makes
/// `@unchecked Sendable` sound here. A single
/// shared `JSONEncoder`/`JSONDecoder` pair was also held before; those types
/// are not safe for concurrent use, so every call now creates its own
/// encoder/decoder (cheap at this client's call rate). Cookie storage stays
/// disabled on the session configuration below (`nil` storage, never accept,
/// never set), so no cookie surface remains to audit beyond that.
final class APIClient: @unchecked Sendable {
    static let shared = APIClient()

    /// Answer to a GET, shared by everyone who asked for the same thing at the same time.
    private struct Answer: Sendable {
        var data: Data
        var status: Int
        var etag: String?
    }

    private let session: URLSession
    private let reads = SharedRequests<Answer>()

    init() {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        // Responses hold health data: only DiskCache keeps them, and sign-out clears it.
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if DEBUG
        if DemoMode.isOn { config.protocolClasses = [DemoServer.self] }
        #endif
        // Left behind by versions that used the shared cache.
        URLCache.shared.removeAllCachedResponses()
        session = URLSession(configuration: config)
    }

    private func url(_ path: String) throws -> URL {
        // `path` starts with "/" and may carry a query string.
        guard let base = ServerConfig.baseURL,
              let url = URL(string: "api/v1" + path, relativeTo: base.appendingPathComponent("")) else {
            throw APIError.noServer
        }
        return url.absoluteURL
    }

    private func errorMessage(_ data: Data) -> String? {
        // Per-call decoder: JSONDecoder is not safe to share across tasks.
        (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
    }

    @discardableResult
    private func raw(_ method: String, _ path: String, body: Data? = nil, etag: String? = nil, token: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try url(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = try token ?? KeychainToken.read()
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        // A read that starts now must not get an answer from before this write.
        let isWrite = method != "GET"
        if isWrite { reads.forget() }
        defer { if isWrite { reads.forget() } }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }

        if http.statusCode == 401 {
            if !path.hasPrefix("/auth/") {
                NotificationCenter.default.post(
                    name: .apiUnauthorized, object: nil, userInfo: token.map { ["token": $0] }
                )
            }
            let message = errorMessage(data)
            throw message.map { APIError.http(status: 401, message: $0) } ?? APIError.unauthorized
        }
        if http.statusCode == 304 { return (data, http) }
        guard (200..<300).contains(http.statusCode) else {
            let message = errorMessage(data)
                ?? String(localized: "The server refused the request (\(http.statusCode)).")
            throw APIError.http(status: http.statusCode, message: message)
        }
        return (data, http)
    }

    /// One GET; identical ones running at the same time (same account, path and ETag) share it.
    private func read(_ path: String, etag: String? = nil) async throws -> Answer {
        let token = try KeychainToken.read()
        return try await reads.value(for: .init(token: token, path: path, etag: etag)) {
            let (data, http) = try await self.raw("GET", path, etag: etag, token: token)
            return Answer(data: data, status: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"))
        }
    }

    /// Decodes a server answer. `path` only names the request in the error report.
    func decode<T: Decodable>(_ data: Data, path: String? = nil) throws -> T {
        do {
            return try decoded(data)
        } catch {
            ErrorReporter.decodingFailed(error, model: T.self, path: path)
            #if DEBUG
            DemoMode.note("\(path ?? "?") as \(T.self): \(error)")
            #endif
            throw APIError.decoding(String(describing: error))
        }
    }

    private func decoded<T: Decodable>(_ data: Data) throws -> T {
        // An empty body is read as JSON `null`, so optional results decode to nil.
        let data = data.isEmpty ? Data("null".utf8) : data
        // Per-call decoder: JSONDecoder is not safe to share across tasks.
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Reads a list or record. With a cache key the answer is kept for offline use, and
    /// writes still waiting in the outbox are shown on top of it.
    ///
    /// `fresh`: only what the server holds now, without waiting writes and without falling
    /// back to the cached copy. The copy is used only when the server confirms its ETag.
    func get<T: Decodable>(
        _ path: String, cache cacheKey: DiskCache.Key? = nil, fresh: Bool = false
    ) async throws -> T {
        do {
            return try await fetch(path, cache: cacheKey, fresh: fresh)
        } catch {
            guard Self.isWorthRetrying(error) else { throw error }
        }
        try await Task.sleep(for: .milliseconds(250))
        do {
            return try await fetch(path, cache: cacheKey, fresh: fresh)
        } catch {
            ErrorReporter.requestFailed(error, method: "GET", path: path)
            // Only a missing connection or server trouble may be hidden by the cached copy.
            guard !fresh, Self.isWorthRetrying(error), let cacheKey,
                  let cached = DiskCache.readRaw(cacheKey),
                  let value = readable(cached.data, as: T.self) else { throw error }
            return value
        }
    }

    private func readable<T: Decodable>(_ data: Data, as type: T.Type) -> T? {
        do {
            let value: T = try decoded(data)
            return value
        } catch {
            return nil
        }
    }

    private static func isWorthRetrying(_ error: Error) -> Bool {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled { return false }
        return OutboxRules.isRetryable(error)
    }

    private func fetch<T: Decodable>(
        _ path: String, cache cacheKey: DiskCache.Key?, fresh: Bool
    ) async throws -> T {
        guard let cacheKey else {
            return try decode(try await read(path).data, path: path)
        }
        // A write sent while this request runs may be missing from the answer.
        var pending = await Outbox.shared.pending(for: cacheKey)
        let cached = DiskCache.readRaw(cacheKey)
        var answer = try await read(path, etag: cached?.etag)
        if answer.status == 304 {
            // Read again: a write may have changed the copy in the meantime. A fresh read
            // wants exactly the copy the ETag stands for.
            let current = fresh ? cached : (DiskCache.readRaw(cacheKey) ?? cached)
            if let current, let value = readable(current.data, as: T.self) { return value }
            answer = try await read(path)
        }
        let data = answer.data
        // Decoded first: an answer the app cannot read must not replace a good copy.
        let value: T = try decode(data, path: path)
        // Signed out or switched account while waiting: leave nothing behind.
        guard DiskCache.currentUserId() == cacheKey.userId else { return value }

        var shown = data
        while true {
            shown = OptimisticCache.overlay(data, name: cacheKey.name, items: pending)
            DiskCache.writeRaw(
                cacheKey, etag: pending.isEmpty ? answer.etag : nil, data: shown
            )
            // A write queued during the save was patched into the old copy: add it to the new one.
            let known = pending
            let added = await Outbox.shared.pending(for: cacheKey).filter { item in
                !known.contains { $0.id == item.id && $0.body == item.body }
            }
            if added.isEmpty { break }
            pending += added
        }
        guard !fresh, !pending.isEmpty, let merged = readable(shown, as: T.self) else { return value }
        return merged
    }

    func encodeBody<B: Encodable>(_ body: B) throws -> Data {
        // Per-call encoder: JSONEncoder is not safe to share across tasks.
        try JSONEncoder().encode(body)
    }

    /// Sends a write kept in the offline outbox. Returns the response body:
    /// a replayed create answers with the server record, whose id the queue
    /// needs for the writes that still address the placeholder (temp) id.
    /// `token` is the one of the account that owns the queue.
    func replay(_ method: String, _ path: String, body: Data?, token: String?) async throws -> Data {
        let (data, _) = try await raw(method, path, body: body, token: token)
        return data
    }

    /// A write that waits in the outbox when the network is down. Returns the response body when it
    /// was sent, nil when it was queued. Either way the cached copy shows the change afterwards.
    /// A write never overtakes a pending one it depends on.
    func writeOrQueue(
        _ method: String,
        _ path: String,
        body: Data?,
        kind: OutboxKind,
        key: String,
        person: String
    ) async throws -> Data? {
        guard OutboxRules.isSane(body) else {
            throw APIError.http(status: 400, message: OutboxRules.rejectedNumberMessage)
        }
        // The account may change while the request runs: the write belongs to this one.
        let userId = DiskCache.currentUserId()
        var write = OutboxItem(
            id: newId(), kind: kind, personId: person, key: key,
            method: method, path: path, body: body, createdAt: Date()
        )
        if await Outbox.shared.mustQueue(write) {
            guard let userId, await Outbox.shared.enqueue(write, userId: userId) else { throw APIError.unauthorized }
            OptimisticCache.apply(write, userId: userId)
            await Outbox.shared.flush()
            return nil
        }
        do {
            let (data, _) = try await raw(method, path, body: body)
            if let userId { OptimisticCache.delivered(write, response: data, userId: userId) }
            await Outbox.shared.dropSuperseded(by: write)
            return data
        } catch {
            guard OutboxRules.isRetryable(error) else { throw error }
            write.attempted = OutboxRules.mayHaveReachedServer(error)
            guard let userId, await Outbox.shared.enqueue(write, userId: userId) else { throw error }
            OptimisticCache.apply(write, userId: userId)
            return nil
        }
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B) async throws -> T {
        let (data, _) = try await raw(method, path, body: try encodeBody(body))
        return try decode(data, path: path)
    }

    /// Write without a response body (the API answers 204).
    func sendNoContent<B: Encodable>(_ method: String, _ path: String, body: B) async throws {
        try await raw(method, path, body: try encodeBody(body))
    }

    func sendNoContent(_ method: String, _ path: String) async throws {
        try await raw(method, path)
    }
}

/// Percent-encodes one path segment (ids are server/client generated strings).
func seg(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
}

