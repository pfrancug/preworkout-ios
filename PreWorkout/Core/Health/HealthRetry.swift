import Foundation

/// Shared retry/backoff policy for the Health sync engines (`HealthSync`,
/// `HealthWeightSync`): attempt count, delays and transient-error
/// classification. The engines keep their own stop conditions and error
/// tails; only this duplicated policy lives here.
enum HealthRetry {
    static let maxAttempts = 3
    static let delaysNanoseconds: [UInt64] = [400_000_000, 800_000_000, 1_600_000_000]

    /// Delay after the given failed attempt (1-based), or nil when no retry follows.
    static func delayNanoseconds(afterFailedAttempt attempt: Int) -> UInt64? {
        guard attempt >= 1, attempt < maxAttempts else { return nil }
        return delaysNanoseconds[attempt - 1]
    }

    /// Network drops from backgrounding, timeouts, and a locked Turso write (503 / SQLITE_BUSY).
    static func isTransient(_ error: Error) -> Bool {
        if let url = error as? URLError {
            switch url.code {
            case .networkConnectionLost, .timedOut, .notConnectedToInternet,
                 .dataNotAllowed, .internationalRoamingOff, .callIsActive,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                break
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNetworkConnectionLost,
                 NSURLErrorTimedOut,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorDataNotAllowed,
                 NSURLErrorInternationalRoamingOff,
                 NSURLErrorCallIsActive,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed:
                return true
            default:
                break
            }
        }
        if case APIError.http(let status, let message) = error {
            if status == 503 || status == 429 || status == 408 || status == 425 {
                return true
            }
            if status >= 500 {
                let lower = message.lowercased()
                if lower.contains("sqlite_busy")
                    || lower.contains("database is locked")
                    || lower.contains("hrana stream") {
                    return true
                }
            }
        }
        return false
    }

    /// The server refused the content itself; sending the same batch again cannot help.
    static func isRejection(_ error: Error) -> Bool {
        guard case APIError.http(let status, _) = error else { return false }
        return status == 400 || status == 413 || status == 422
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }
}

/// JSON persistence in `UserDefaults` shared by small Health stores
/// (known own samples, imported-nutrition ledger). Keys stay with each store.
enum HealthDefaultsJSON {
    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
