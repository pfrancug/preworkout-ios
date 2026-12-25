import Foundation
import TelemetryDeck

/// The "Share diagnostics" opt-out for crash reports and usage analytics.
/// A missing value means on.
enum Diagnostics {
    static let enabledKey = "diagnosticsEnabled"

    static var isEnabled: Bool { isEnabled(in: .standard) }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}

/// Anonymous product analytics via TelemetryDeck.
/// Disabled in Debug and when the App ID is empty. Never send names, emails, or Health/weight values.
/// TestFlight builds are marked testMode so their signals show only when the
/// TelemetryDeck dashboard Test Mode toggle is on.
enum Analytics {
    private static let flag = Flag()
    private static let firstOpenKey = "preworkout.analytics.firstOpenRecorded"

    static func start() {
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

    static func send(_ name: String, _ parameters: [String: String] = [:]) {
#if DEBUG
        return
#else
        guard flag.config != nil, Diagnostics.isEnabled else { return }
        TelemetryDeck.signal(name, parameters: sanitized(parameters))
#endif
    }

    /// Free text the user typed never leaves the device.
    static func sanitized(_ parameters: [String: String]) -> [String: String] {
        var result = parameters
        result["query"] = nil
        return result
    }

    /// Starts the SDK on first opt-in; later changes only mute or unmute it,
    /// which also covers the signals the SDK sends on its own.
    private static func apply() {
        let enabled = Diagnostics.isEnabled
        if let config = flag.config {
            config.analyticsDisabled = !enabled
            return
        }
        guard enabled else { return }
        let appID = plist("TelemetryDeckAppID")
        guard !appID.isEmpty else { return }
        // SDK 2.x sends to /v2/ unless a namespace is set. The dashboard app
        // uses TelemetryDeckNamespace from Info.plist; without it, signals
        // never appear even with Test Mode on.
        let namespace = plist("TelemetryDeckNamespace")
        let config = TelemetryDeck.Config(
            appID: appID,
            namespace: namespace.isEmpty ? nil : namespace
        )
        // Release TestFlight builds would otherwise be treated as production.
        config.testMode = isTestFlight
        TelemetryDeck.initialize(config: config)
        // Stored before anything writes UserDefaults and re-enters here.
        flag.set(config)
        recordFirstOpenIfNeeded()
    }

    static func countBucket(_ count: Int) -> String {
        switch count {
        case ...0: return "0"
        case 1: return "1"
        case 2...5: return "2-5"
        case 6...20: return "6-20"
        case 21...50: return "21-50"
        case 51...100: return "51-100"
        default: return "100+"
        }
    }

    static func durationBucket(seconds: Double) -> String {
        let minutes = seconds / 60
        switch minutes {
        case ..<15: return "<15m"
        case 15..<30: return "15-30m"
        case 30..<60: return "30-60m"
        case 60..<90: return "60-90m"
        default: return "90m+"
        }
    }

    static func exerciseCountBucket(_ count: Int) -> String {
        switch count {
        case ...0: return "0"
        case 1: return "1"
        case 2...3: return "2-3"
        case 4...6: return "4-6"
        case 7...10: return "7-10"
        default: return "11+"
        }
    }

    static func queryLengthBucket(_ count: Int) -> String {
        switch count {
        case ...0: return "0"
        case 1...2: return "1-2"
        case 3...5: return "3-5"
        case 6...10: return "6-10"
        case 11...20: return "11-20"
        case 21...40: return "21-40"
        default: return "40+"
        }
    }

    /// Lowercased, trimmed search text, capped at 40 characters. Used on device
    /// to report a zero-result search once; the text itself is never sent.
    static func normalizedSearchQuery(_ query: String) -> String {
        String(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(40))
    }

    /// Once per install. Existing installs (session, person, or saved tab) are
    /// marked without sending, so an upgrade is not counted as a first open.
    private static func recordFirstOpenIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: firstOpenKey) == nil else { return }
        defaults.set(true, forKey: firstOpenKey)
        let existingInstall =
            KeychainToken.get() != nil
            || !(defaults.string(forKey: "preworkout.activePersonId") ?? "").isEmpty
            || defaults.object(forKey: "preworkout.tab") != nil
            || defaults.object(forKey: "preworkout.live.defaultRest") != nil
        guard !existingInstall else { return }
        send("App.firstOpen")
        send("Onboarding.stepViewed", ["step": "firstOpen"])
    }

    private static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    private static func plist(_ key: String) -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TelemetryDeck.Config?

        func set(_ config: TelemetryDeck.Config) {
            lock.lock()
            value = config
            lock.unlock()
        }

        /// Non-nil once the SDK is initialized.
        var config: TelemetryDeck.Config? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}
