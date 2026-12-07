import Foundation
import Sentry

/// Starts Sentry once at launch (non-DEBUG builds only; see `start()`).
/// Events are anonymous and scrubbed of Health/weight data by protected key.
enum SentryBootstrap {
    private static let anonymousIdKey = "preworkout.sentry.anonymousUserId"

    /// Health-related key fragments (normalized: folded, lowercased, split on
    /// non-alphanumerics and camelCase boundaries). A dictionary entry whose
    /// key matches one of these is redacted wholesale, whatever its value
    /// type — numbers under a health key never leave the device. Short
    /// fragments must match a whole key token (`fat`, `kcal`, `bmi`); longer
    /// ones may also span the joined key (`bodyMass`, `stepCount`).
    private static let protectedHealthKeyFragments = [
        "weight", "weight", "bodymass", "bodyfat", "fatmass", "leanmass", "musclemass", "bmi",
        "steps", "stepcount", "kroki",
        "nutrition", "odzywianie", "kcal", "calorie", "calories", "kalorie",
        "energyburned", "activeenergy", "protein", "bialko", "carbs", "carbohydrate", "fat",
        "heartrate", "tetno", "pulse", "distance", "dystans",
        "healthkit", "hkquantity", "hkmetadata", "hkunit", "hksample", "hkworkout", "hkstatistics",
        "glucose", "bloodpressure", "cisnienie", "sleep", "spo2", "vo2max", "ecg",
        "waist", "height", "height",
    ]

    static func start() {
        // Decision: Sentry is not started in DEBUG builds (the same gate as
        // Analytics) — local debug crashes stay local and never reach the
        // Sentry project. Release/TestFlight builds start it, and every event
        // still passes the key-based scrubber below before sending.
#if DEBUG
        return
#else
        SentrySDK.start { options in
            options.dsn = Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String
            options.sendDefaultPii = false
            options.tracesSampleRate = 0.1
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableCaptureFailedRequests = false
            options.releaseName = releaseName
            options.environment = environment
            options.beforeSend = { event in
                scrub(event)
                return event
            }
        }
        assignAnonymousUser()
#endif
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

    @discardableResult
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
        if let breadcrumbs = event.breadcrumbs {
            for crumb in breadcrumbs {
                if let message = crumb.message, mentionsProtectedHealthKey(message) {
                    crumb.message = "[redacted]"
                }
                if let data = crumb.data {
                    let cleaned = scrubDictionary(data)
                    for (key, value) in cleaned {
                        crumb.setData(value: value, key: key)
                    }
                }
            }
        }
        if let request = event.request {
            request.cookies = nil
            request.headers = nil
            request.queryString = nil
            event.request = request
        }
        // Exception values are free text without keys: drop the whole value
        // when it mentions a protected health key (e.g. "weight: 82 kg"); the
        // exception type and stacktrace stay, so the crash remains groupable.
        if let exceptions = event.exceptions {
            for exception in exceptions {
                if let value = exception.value, mentionsProtectedHealthKey(value) {
                    exception.value = "[redacted]"
                }
            }
            event.exceptions = exceptions
        }
        if let message = event.message?.formatted, mentionsProtectedHealthKey(message) {
            event.message = SentryMessage(formatted: "[redacted]")
        }
        return event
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
    private static func scrubDictionary(_ input: [String: Any]) -> [String: Any] {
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
