import Foundation

/// One own Health sample as `pushDiary` needs to remember it: the anchored
/// query (N15) only returns new/changed samples, so the version and value of
/// every own sample is kept here (updated from each anchored drain and after
/// each batch we write) and consulted instead of re-scanning all of Health.
struct KnownWeightSample: Codable {
    var kg: Double
    var version: Int
    var uuid: String
}

enum KnownWeightStore {
    private static func key(_ person: String) -> String {
        "preworkout.health.knownWeight.\(DiskCache.currentUserId() ?? "-").\(person)"
    }

    static func load(person: String) -> [String: KnownWeightSample] {
        HealthDefaultsJSON.load([String: KnownWeightSample].self, key: key(person)) ?? [:]
    }

    static func save(_ value: [String: KnownWeightSample], person: String) {
        HealthDefaultsJSON.save(value, key: key(person))
    }
}
