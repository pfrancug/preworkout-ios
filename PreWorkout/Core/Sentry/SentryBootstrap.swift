import Foundation
import Sentry

/// Runs Sentry while diagnostics are shared (non-DEBUG builds only; see
/// `start()`). Events are anonymous, scrubbed of Health/weight data by protected
/// key and of record ids and query strings in URLs.
enum SentryBootstrap {
    private static let anonymousIdKey = "preworkout.sentry.anonymousUserId"

    /// Health-related key fragments (normalized: folded, lowercased, split on
    /// non-alphanumerics and camelCase boundaries). A dictionary entry whose
    /// key matches one of these is redacted wholesale, whatever its value
    /// type — numbers under a health key never leave the device. Short
    /// fragments must match a whole key token (`fat`, `kcal`, `bmi`); longer
    /// ones may also span the joined key (`bodyMass`, `stepCount`).
    private static let protectedHealthKeyFragments = [
        "weight", "bodymass", "bodyfat", "fatmass", "leanmass", "musclemass", "bmi",
        "steps", "stepcount", "kroki",
        "nutrition", "odzywianie", "kcal", "calorie", "calories", "kalorie",
        "energyburned", "activeenergy", "protein", "bialko", "carbs", "carbohydrate", "fat",
        "heartrate", "tetno", "pulse", "distance", "dystans",
        "healthkit", "hkquantity", "hkmetadata", "hkunit", "hksample", "hkworkout", "hkstatistics",
        "glucose", "bloodpressure", "cisnienie", "sleep", "spo2", "vo2max", "ecg",
        "waist", "height",
    ]

    static func start() {
        // Decision: Sentry is not started in DEBUG builds (the same gate as
        // Analytics) — local debug crashes stay local and never reach the
        // Sentry project. Release/TestFlight builds start it, and every event
        // still passes the scrubber below before sending.
#if DEBUG
        return
#else
        // The opt-out can change while the app runs.
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            apply()
        }
        apply()
#endif
    }

    private static func apply() {
        guard Diagnostics.isEnabled else {
            if SentrySDK.isEnabled { SentrySDK.close() }
            return
        }
        guard !SentrySDK.isEnabled else { return }
        SentrySDK.start { options in
            options.dsn = Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String
            options.sendDefaultPii = false
            options.tracesSampleRate = 0.1
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableCaptureFailedRequests = false
            options.releaseName = releaseName
            options.environment = environment
            // Sentry 9 also passes transactions through beforeSend; their child
            // spans are only reachable through beforeSendSpan.
            options.beforeSend = { event in
                guard Diagnostics.isEnabled else { return nil }
                return scrub(event)
            }
            options.beforeSendSpan = { span in
                if let description = span.spanDescription {
                    span.spanDescription = scrubText(description)
                }
                for (key, value) in span.data {
                    if droppedURLKeys.contains(key) {
                        span.removeData(key: key)
                    } else if let text = value as? String {
                        span.setData(value: scrubText(text), key: key)
                    }
                }
                return span
            }
        }
        assignAnonymousUser()
    }

    private static var releaseName: String {
        let id = Bundle.main.bundleIdentifier ?? "preworkout"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(id)@\(version)+\(build)"
    }

    private static var environment: String {
        // Only reached outside DEBUG (`start()` returns early there).
        isTestFlight ? "testflight" : "production"
    }

    private static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    private static func assignAnonymousUser() {
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: anonymousIdKey) ?? {
            let created = UUID().uuidString
            defaults.set(created, forKey: anonymousIdKey)
            return created
        }()
        let user = Sentry.User(userId: id)
        user.email = nil
        user.username = nil
        user.ipAddress = nil
        user.name = nil
        SentrySDK.setUser(user)
    }

    private static func scrub(_ event: Event) -> Event {
        if let user = event.user {
            user.email = nil
            user.username = nil
            user.ipAddress = nil
            user.name = nil
            if let data = user.data {
                user.data = scrubDictionary(data)
            }
            event.user = user
        }
        if let extra = event.extra {
            event.extra = scrubDictionary(extra)
        }
        if let tags = event.tags {
            event.tags = scrubStringMap(tags)
        }
        if let context = event.context {
            event.context = scrubDictionary(context) as? [String: [String: Any]]
        }
        if let transaction = event.transaction {
            event.transaction = scrubText(transaction)
        }
        if let breadcrumbs = event.breadcrumbs {
            for crumb in breadcrumbs {
                if let message = crumb.message {
                    crumb.message = redactedText(message)
                }
                if let data = crumb.data {
                    let scrubbed = scrubURLFields(scrubDictionary(data))
                    // Every old key is written: nil removes the dropped ones.
                    for key in data.keys {
                        crumb.setData(value: scrubbed[key], key: key)
                    }
                }
            }
        }
        if let request = event.request {
            request.cookies = nil
            request.headers = nil
            request.queryString = nil
            request.fragment = nil
            request.url = request.url.map(scrubURL)
            event.request = request
        }
        // Exception values are free text without keys: drop the whole value
        // when it mentions a protected health key (e.g. "weight: 82 kg"); the
        // exception type and stacktrace stay, so the crash remains groupable.
        if let exceptions = event.exceptions {
            for exception in exceptions {
                if let value = exception.value {
                    exception.value = redactedText(value)
                }
            }
            event.exceptions = exceptions
        }
        if let message = event.message?.formatted {
            let cleaned = redactedText(message)
            if cleaned != message {
                event.message = SentryMessage(formatted: cleaned)
            }
        }
        return event
    }

    private static let droppedURLKeys: Set<String> = ["http.query", "http.fragment"]

    /// Redacts the whole text when it mentions Health data; otherwise only
    /// strips ids and query strings from URLs in it.
    static func redactedText(_ text: String) -> String {
        mentionsProtectedHealthKey(text) ? "[redacted]" : scrubText(text)
    }

    /// Scrubs URLs, API paths and UUIDs inside free text.
    static func scrubText(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false)
            .map { word -> String in
                word.contains("://") || word.hasPrefix("/") ? scrubURL(String(word)) : String(word)
            }
            .joined(separator: " ")
            .replacingOccurrences(
                of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
                with: ":id",
                options: .regularExpression
            )
    }

    /// Drops the query and fragment and replaces path segments that contain a
    /// digit (record ids, dates) with `:id`. Scheme, host and `v1`-style
    /// version segments stay.
    static func scrubURL(_ raw: String) -> String {
        let trimmed = raw.prefix { $0 != "?" && $0 != "#" }
        var pathStart = trimmed.startIndex
        if let scheme = trimmed.range(of: "://") {
            pathStart = trimmed[scheme.upperBound...].firstIndex(of: "/") ?? trimmed.endIndex
        }
        let path = trimmed[pathStart...]
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment -> String in
                let isVersion = segment.first == "v" && segment.dropFirst().allSatisfy(\.isNumber)
                return segment.contains(where: \.isNumber) && !isVersion ? ":id" : String(segment)
            }
            .joined(separator: "/")
        return String(trimmed[..<pathStart]) + path
    }

    static func scrubURLFields(_ input: [String: Any]) -> [String: Any] {
        var output: [String: Any] = [:]
        for (key, value) in input where !droppedURLKeys.contains(key) {
            if let text = value as? String {
                output[key] = scrubText(text)
            } else {
                output[key] = value
            }
        }
        return output
    }

    /// Free-text fields (exception values, log messages) carry no keys, so the
    /// only available signal is a mention of a protected health key in the
    /// text itself; the whole text is then redacted by the caller.
    private static func mentionsProtectedHealthKey(_ text: String) -> Bool {
        isProtectedHealthKey(text)
    }

    private static func isProtectedHealthKey(_ key: String) -> Bool {
        let tokens = keyTokens(key)
        let joined = tokens.joined()
        return protectedHealthKeyFragments.contains { fragment in
            tokens.contains(fragment) || (fragment.count >= 5 && joined.contains(fragment))
        }
    }

    /// Splits a key (or free text) into lowercase, diacritic-folded tokens on
    /// non-alphanumeric boundaries and camelCase transitions (`bodyMass` ->
    /// ["body", "mass"], `weight_kg` -> ["weight", "kg"]).
    private static func keyTokens(_ text: String) -> [String] {
        let folded = text.folding(options: .diacriticInsensitive, locale: nil)
        var tokens: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                // Split camelCase humps only (body|Mass); acronym runs stay one
                // token (BMI, HKQuantity), matching fragments after lowercasing.
                if CharacterSet.uppercaseLetters.contains(scalar), !current.isEmpty,
                   current.last?.isLowercase == true {
                    tokens.append(current.lowercased())
                    current = ""
                }
                current.append(Character(scalar))
            } else if !current.isEmpty {
                tokens.append(current.lowercased())
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current.lowercased())
        }
        return tokens
    }

    /// Key-based recursion: an entry under a protected health key is redacted
    /// wholesale (including nested numbers); every other value is kept as is
    /// and only recursed into when it is a dictionary or an array of them.
    /// String values under non-health keys are not word-scanned.
    static func scrubDictionary(_ input: [String: Any]) -> [String: Any] {
        var output: [String: Any] = [:]
        for (key, value) in input {
            if isProtectedHealthKey(key) {
                output[key] = "[redacted]"
                continue
            }
            if let nested = value as? [String: Any] {
                output[key] = scrubDictionary(nested)
            } else if let list = value as? [Any] {
                output[key] = list.map { item -> Any in
                    if let nested = item as? [String: Any] {
                        return scrubDictionary(nested)
                    }
                    return item
                }
            } else {
                output[key] = value
            }
        }
        return output
    }

    private static func scrubStringMap(_ input: [String: String]) -> [String: String] {
        var output: [String: String] = [:]
        for (key, value) in input {
            output[key] = isProtectedHealthKey(key) ? "[redacted]" : value
        }
        return output
    }
}
