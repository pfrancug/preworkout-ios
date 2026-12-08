import Foundation

extension Notification.Name {
    /// Posted when the server answers 401 outside `/auth/*` (session expired).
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
        case .decoding(let detail): return String(localized: "Data error: \(detail)")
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
        return message
    }
}

private struct ErrorBody: Decodable { let error: String? }
private struct Empty: Encodable {}

/// JSON client for the PreWorkout Hono API (`/api/v1/*`, decision B: path versioning).
/// Auth = Keychain Bearer token from Sign in with Apple (`POST /api/v1/auth/apple/native`) only;
/// no cookies are stored or sent.
///
/// Concurrency audit (S6): `URLSession` is thread-safe and is the only stored
/// state, which is what makes `@unchecked Sendable` sound here. A single
/// shared `JSONEncoder`/`JSONDecoder` pair was also held before; those types
/// are not safe for concurrent use, so every call now creates its own
/// encoder/decoder (cheap at this client's call rate). Cookie storage stays
/// disabled on the session configuration below (`nil` storage, never accept,
/// never set), so no cookie surface remains to audit beyond that.
final class APIClient: @unchecked Sendable {
    static let shared = APIClient()

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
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
    private func raw(_ method: String, _ path: String, body: Data? = nil, etag: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try url(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = KeychainToken.get() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }

        if http.statusCode == 401 {
            if !path.hasPrefix("/auth/") {
                NotificationCenter.default.post(name: .apiUnauthorized, object: nil)
            }
            let message = errorMessage(data)
            throw message.map { APIError.http(status: 401, message: $0) } ?? APIError.unauthorized
        }
        if http.statusCode == 304 { return (data, http) }
        guard (200..<300).contains(http.statusCode) else {
            let message = errorMessage(data)
                ?? "\(method) \(path) failed (\(http.statusCode))"
            throw APIError.http(status: http.statusCode, message: message)
        }
        return (data, http)
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        // An empty body is read as JSON `null`, so optional results decode to nil.
        let data = data.isEmpty ? Data("null".utf8) : data
        do {
            // Per-call decoder: JSONDecoder is not safe to share across tasks.
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    func get<T: Decodable>(_ path: String, cache cacheKey: DiskCache.Key? = nil) async throws -> T {
        let cached = cacheKey.flatMap { DiskCache.readRaw($0) }
        do {
            let (data, http) = try await raw("GET", path, etag: cached?.etag)
            if http.statusCode == 304, let cached {
                return try decode(cached.data)
            }
            if let cacheKey {
                DiskCache.writeRaw(cacheKey, etag: http.value(forHTTPHeaderField: "ETag"), data: data)
            }
            return try decode(data)
        } catch {
            if OutboxRules.isRetryable(error) {
                try? await Task.sleep(for: .milliseconds(250))
                do {
                    let (data, http) = try await raw("GET", path, etag: cached?.etag)
                    if http.statusCode == 304, let cached {
                        return try decode(cached.data)
                    }
                    if let cacheKey {
                        DiskCache.writeRaw(cacheKey, etag: http.value(forHTTPHeaderField: "ETag"), data: data)
                    }
                    return try decode(data)
                } catch {
                    if let cached, isCacheFallback(error) { return try decode(cached.data) }
                    throw error
                }
            }
            if let cached, isCacheFallback(error) { return try decode(cached.data) }
            throw error
        }
    }

    /// Network or 5xx failures can fall back to a cached body; auth errors must not.
    private func isCacheFallback(_ error: Error) -> Bool {
        if case APIError.unauthorized = error { return false }
        if case APIError.http(let status, _) = error, status == 401 { return false }
        return true
    }

    func encodeBody<B: Encodable>(_ body: B) throws -> Data {
        // Per-call encoder: JSONEncoder is not safe to share across tasks.
        try JSONEncoder().encode(body)
    }

    /// Sends a write kept in the offline outbox. Returns the response body:
    /// a replayed create answers with the server record, whose id the queue
    /// needs for the writes that still address the placeholder (temp) id.
    func replay(_ method: String, _ path: String, body: Data?) async throws -> Data {
        let (data, _) = try await raw(method, path, body: body)
        return data
    }

    /// A write that waits in the outbox when the network is down. Returns the response body when it
    /// was sent, nil when it was queued (the caller then shows the change from the cache).
    /// A pending write of the same thing is replaced instead of overtaken.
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
        if await Outbox.shared.hasPending(kind: kind, person: person, key: key) {
            await Outbox.shared.enqueue(kind: kind, person: person, key: key, method: method, path: path, body: body)
            await Outbox.shared.flush()
            return nil
        }
        do {
            let (data, _) = try await raw(method, path, body: body)
            return data
        } catch {
            guard OutboxRules.isRetryable(error) else { throw error }
            await Outbox.shared.enqueue(kind: kind, person: person, key: key, method: method, path: path, body: body)
            return nil
        }
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B) async throws -> T {
        let (data, _) = try await raw(method, path, body: try encodeBody(body))
        return try decode(data)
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

