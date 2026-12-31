import Foundation

/// Pure mapping between the server-stored per-person exercise collections
/// (`exerciseCollections` in settings; web `EXERCISE_DATASETS` in
/// `shared/exerciseTokens.ts`) and the local inverted `hiddenDatasets` list.
///
/// Semantics:
/// - server value `nil` (absent field, old payloads) leaves the current local
///   state unchanged;
/// - empty array means all server-expressible datasets are enabled;
/// - a non-empty array means exactly those datasets are enabled;
/// - unknown server tokens are ignored defensively (additive server changes).
///
/// The server cannot express the iOS-only `other` dataset (web maps a missing
/// source into `calisthenics`), so `other` is never changed by a server value:
/// its current local state is preserved. Server-known datasets are hidden even
/// when not present in the current library yet, so one appearing later starts
/// in the selected state.
enum ExerciseCollections {
    /// Server tokens in canonical order (`EXERCISE_DATASETS`).
    static let serverTokens = ["free-exercise-db", "calisthenics", "custom"]

    /// iOS dataset keys the server can express. The iOS key for the server's
    /// `free-exercise-db` token is `gym` (`ExerciseDataset.key(of:)`).
    static let serverKnownKeys: Set<String> = ["calisthenics", "gym", "custom"]

    private static func localKey(forServerToken token: String) -> String? {
        switch token {
        case "free-exercise-db", "gym": return "gym"
        case "calisthenics": return "calisthenics"
        case "custom": return "custom"
        default: return nil
        }
    }

    /// Computes the hidden set to store locally from a server value.
    /// `knownKeys` are the dataset keys present in the current library;
    /// `currentHidden` is the local-only state kept for server-inexpressible keys.
    static func hiddenDatasets(
        serverCollections: [String]?,
        knownKeys: Set<String>,
        currentHidden: Set<String>
    ) -> Set<String> {
        guard let serverCollections else { return currentHidden }
        let selected: Set<String> = serverCollections.isEmpty
            ? serverKnownKeys
            : Set(serverCollections.compactMap(localKey(forServerToken:)))
        let preservedLocal = currentHidden.intersection(knownKeys).subtracting(serverKnownKeys)
        return serverKnownKeys.subtracting(selected).union(preservedLocal)
    }

    /// The server reads an empty list as "all on", so the last dataset it knows
    /// has to stay on.
    static func canHide(_ key: String, hiddenDatasets: Set<String>) -> Bool {
        !serverKnownKeys.contains(key) || !serverCollections(hiddenDatasets: hiddenDatasets.union([key])).isEmpty
    }

    /// The server tokens to persist for a local hidden set: every
    /// server-expressible dataset that is not hidden, in canonical order.
    /// An empty result means "all enabled" in server semantics.
    static func serverCollections(hiddenDatasets: Set<String>) -> [String] {
        serverTokens.filter { token in
            guard let key = localKey(forServerToken: token) else { return false }
            return !hiddenDatasets.contains(key)
        }
    }
}
