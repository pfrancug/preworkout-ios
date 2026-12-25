import Foundation
import HealthKit
import Sentry

/// Reports errors the app handled itself, so they are visible outside the phone too.
/// A report has only types, field names, status codes and a path without ids: never a value,
/// a server message or an id. Each one is sent once per launch, and only while diagnostics
/// are shared. No connection, cancelled work and an expired session are not errors.
enum ErrorReporter {
    struct Report: Equatable {
        var summary: String
        var details: [String: String]

        var fingerprint: [String] {
            [summary] + details.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        }
    }

    // MARK: What is reported

    /// The app could not read a server answer.
    static func decodingFailed(_ error: Error, model: Any.Type, path: String?) {
        send(decodingReport(error, model: model, path: path))
    }

    /// A read still failed on the server after its retry.
    static func requestFailed(_ error: Error, method: String, path: String) {
        guard let status = Self.status(of: error), status >= 500 else { return }
        let path = Self.template(path)
        send(Report(
            summary: "Request failed: \(method) \(path)",
            details: ["method": method, "path": path, "status": String(status)]
        ))
    }

    /// A change made offline was refused for good; the user has to act on it.
    static func writeRejected(_ item: OutboxItem, reason: String) {
        let path = Self.template(item.path)
        send(Report(
            summary: "Queued write rejected: \(item.method) \(path)",
            details: ["method": item.method, "path": path, "write": item.kind.rawValue, "reason": reason]
        ))
    }

    static func healthSyncFailed(_ error: Error, step: String) {
        guard var details = describe(error) else { return }
        details["step"] = step
        send(Report(summary: "Health sync failed", details: details))
    }

    // MARK: Building

    static func status(of error: Error) -> Int? {
        guard case APIError.http(let status, _) = error else { return nil }
        return status
    }

    /// Class of an error without its text; nil for what is not worth a report.
    static func describe(_ error: Error) -> [String: String]? {
        if HealthRetry.isCancellation(error) || OutboxRules.isNetworkError(error) { return nil }
        if error is KeychainError || error is HealthSyncPausedError { return nil }
        // Health data is encrypted while the phone is locked.
        if (error as? HKError)?.code == .errorDatabaseInaccessible { return nil }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized, .noServer: return nil
            case .http(let status, _): return status == 401 ? nil : ["error": "http", "status": String(status)]
            case .invalidResponse: return ["error": "invalidResponse"]
            case .decoding: return ["error": "decoding"]
            }
        }
        let ns = error as NSError
        return ["error": ns.domain, "code": String(ns.code)]
    }

    static func decodingReport(_ error: Error, model: Any.Type, path: String?) -> Report {
        let path = path.map { template($0) } ?? "-"
        var details = ["model": String(describing: model), "path": path]
        if let error = error as? DecodingError {
            switch error {
            case .typeMismatch(let type, let context):
                details["error"] = "typeMismatch"
                details["expected"] = String(describing: type)
                details["field"] = field(context.codingPath)
            case .valueNotFound(let type, let context):
                details["error"] = "valueNotFound"
                details["expected"] = String(describing: type)
                details["field"] = field(context.codingPath)
            case .keyNotFound(let key, let context):
                details["error"] = "keyNotFound"
                details["field"] = field(context.codingPath + [key])
            case .dataCorrupted(let context):
                details["error"] = "dataCorrupted"
                details["field"] = field(context.codingPath)
            @unknown default:
                details["error"] = "decoding"
            }
        } else {
            details["error"] = "decoding"
        }
        return Report(summary: "Unreadable answer: \(path)", details: details)
    }

    /// "{}.[].name": only keys the models declare are named. Keys of a dictionary come from
    /// the data (dates, record ids).
    static func field(_ codingPath: [CodingKey]) -> String {
        let parts = codingPath.map { key -> String in
            if String(describing: type(of: key)) == "CodingKeys" { return key.stringValue }
            return key.intValue == nil ? "{}" : "[]"
        }
        return parts.isEmpty ? "-" : parts.joined(separator: ".")
    }

    /// Words of the API routes; every other segment is an id or a date.
    private static let routeWords: Set<String> = [
        "account", "activate", "aliases", "apple", "auth", "batch", "calendar", "categories", "days",
        "diary", "entries", "exercises", "export-workouts", "goals", "health", "hidden", "history",
        "logout", "native", "notes", "people", "plans", "resolve", "samples", "search", "session",
        "settings", "steps", "sync-conflicts", "workouts",
    ]

    static func template(_ path: String) -> String {
        let segments = path.prefix { $0 != "?" && $0 != "#" }.split(separator: "/").map(String.init)
        return segments.map { "/" + (routeWords.contains($0) ? $0 : ":id") }.joined()
    }

    // MARK: Sending

    /// Reports sent since launch.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var fingerprints: Set<[String]> = []

        /// False when it was sent before, or when too many different ones were.
        func insert(_ fingerprint: [String]) -> Bool {
            lock.withLock {
                guard fingerprints.count < 30 else { return false }
                return fingerprints.insert(fingerprint).inserted
            }
        }
    }

    private static let sent = Sent()

    private static func send(_ report: Report) {
        guard Diagnostics.isEnabled, SentrySDK.isEnabled, sent.insert(report.fingerprint) else { return }
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: report.summary)
        // Sentry accepts tag values up to 200 characters.
        event.tags = report.details.mapValues { String($0.prefix(200)) }
        event.fingerprint = report.fingerprint
        _ = SentrySDK.capture(event: event)
    }
}
