import Foundation

/// The "Connect to Apple Health" choice, kept per signed-in account: another
/// account on the same phone has to connect Health itself before anything syncs.
enum HealthConsent {
    /// Before consent was per account: one flag for the whole app.
    static let legacyKey = "preworkout.health.connected"
    static let legacyLastSyncKey = "preworkout.health.lastSync"
    static let migratedKey = "preworkout.health.consentPerAccount"

    private static func key(_ userId: String) -> String { legacyKey + "." + userId }
    private static func lastSyncKey(_ userId: String) -> String { legacyLastSyncKey + "." + userId }

    static func isGranted(userId: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let userId, !userId.isEmpty else { return false }
        return defaults.bool(forKey: key(userId))
    }

    static func set(_ granted: Bool, userId: String, defaults: UserDefaults = .standard) {
        if granted {
            defaults.set(true, forKey: key(userId))
        } else {
            defaults.removeObject(forKey: key(userId))
        }
    }

    static func lastSync(userId: String?, defaults: UserDefaults = .standard) -> Date? {
        guard let userId else { return nil }
        return defaults.object(forKey: lastSyncKey(userId)) as? Date
    }

    static func setLastSync(_ date: Date, userId: String, defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: lastSyncKey(userId))
    }

    /// Gives the old app-wide consent to the account that is signed in at the first
    /// launch of this version. `weightAuthorized` covers the weight-only versions,
    /// which stored no flag. Without a signed-in account nothing is decided yet.
    static func migrateLegacy(signedInUser: String?, weightAuthorized: Bool, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey), let userId = signedInUser, !userId.isEmpty else { return }
        if defaults.bool(forKey: legacyKey) || weightAuthorized {
            set(true, userId: userId, defaults: defaults)
        }
        if let last = defaults.object(forKey: legacyLastSyncKey) as? Date {
            setLastSync(last, userId: userId, defaults: defaults)
        }
        closeMigration(defaults: defaults)
    }

    /// From the first account change on, the old flag belongs to nobody.
    static func closeMigration(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: legacyKey)
        defaults.removeObject(forKey: legacyLastSyncKey)
        defaults.set(true, forKey: migratedKey)
    }
}
