import Foundation

/// Pure classification of the exercise picker's empty states (B-1).
///
/// `rawHitCount` is the number of candidate exercises BEFORE the dataset /
/// hidden filtering the picker applies on top: for a query it is the
/// (deduplicated) search hit count, for an empty query it is the count of
/// non-archived exercises that are not excluded as hidden. `visibleHitCount`
/// is what the list actually shows. Keeping the distinction lets the picker
/// tell "matches exist but are filtered off" apart from "truly no hits" —
/// and `ExerciseSearch.noResults` analytics may fire only for the latter.
enum ExercisePickerEmptyState: Equatable {
    /// Show rows (or loading / an in-flight search): no unavailable view.
    case none
    /// Loaded library, empty query, and datasets hide everything that
    /// remains. The picker explains this with copy only (no second sheet).
    case emptyQueryDatasetsOff
    /// A query whose raw hits all filtered off (datasets and/or hidden
    /// exercises excluded by the live-workout picker).
    case queryFilteredOff
    /// Loaded library that is genuinely empty for the picker (no exercises,
    /// or everything archived / hidden-excluded) with no dataset filtering
    /// needed to explain it.
    case emptyLibrary
    /// A settled query with zero raw hits. Only this case may be reported
    /// to `ExerciseSearch.noResults` analytics.
    case noSearchHits

    static func classify(
        queryIsEmpty: Bool,
        searching: Bool,
        loaded: Bool,
        rawHitCount: Int,
        visibleHitCount: Int
    ) -> ExercisePickerEmptyState {
        if visibleHitCount > 0 || searching { return .none }
        if queryIsEmpty {
            // Not loaded yet: the loading indicator / error row owns the
            // surface, never an unavailable view over an unloaded library.
            guard loaded else { return .none }
            return rawHitCount > 0 ? .emptyQueryDatasetsOff : .emptyLibrary
        }
        return rawHitCount > 0 ? .queryFilteredOff : .noSearchHits
    }

    /// Analytics gate: `ExerciseSearch.noResults` fires only for a settled
    /// search with zero raw hits — never for filtered-off hits, and never
    /// while a search is still in flight.
    static func shouldReportNoResults(
        searching: Bool,
        rawHitCount: Int,
        visibleHitCount: Int
    ) -> Bool {
        classify(
            queryIsEmpty: false,
            searching: searching,
            loaded: true,
            rawHitCount: rawHitCount,
            visibleHitCount: visibleHitCount
        ) == .noSearchHits
    }
}
