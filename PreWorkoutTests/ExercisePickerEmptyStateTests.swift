import XCTest

@testable import PreWorkout

/// Pure picker empty-state classification (B-1): datasets-filtered emptiness
/// must be distinguishable from a truly empty library / truly empty search.
final class ExercisePickerEmptyStateTests: XCTestCase {
    private func classify(
        queryIsEmpty: Bool,
        searching: Bool = false,
        loaded: Bool = true,
        rawHitCount: Int,
        visibleHitCount: Int
    ) -> ExercisePickerEmptyState {
        ExercisePickerEmptyState.classify(
            queryIsEmpty: queryIsEmpty,
            searching: searching,
            loaded: loaded,
            rawHitCount: rawHitCount,
            visibleHitCount: visibleHitCount
        )
    }

    func testVisibleHitsNeverClassifyAsEmpty() {
        XCTAssertEqual(classify(queryIsEmpty: true, rawHitCount: 5, visibleHitCount: 3), .none)
        XCTAssertEqual(classify(queryIsEmpty: false, rawHitCount: 2, visibleHitCount: 1), .none)
    }

    func testSearchingNeverClassifiesAsEmpty() {
        XCTAssertEqual(classify(queryIsEmpty: false, searching: true, rawHitCount: 0, visibleHitCount: 0), .none)
        XCTAssertEqual(classify(queryIsEmpty: false, searching: true, rawHitCount: 4, visibleHitCount: 0), .none)
        XCTAssertEqual(classify(queryIsEmpty: true, searching: true, rawHitCount: 4, visibleHitCount: 0), .none)
    }

    func testEmptyQueryLoadedWithRawHitsIsDatasetsOff() {
        // Raw hits remain after archived/hidden exclusion, so datasets hide all.
        XCTAssertEqual(classify(queryIsEmpty: true, rawHitCount: 7, visibleHitCount: 0), .emptyQueryDatasetsOff)
    }

    func testEmptyQueryLoadedWithoutRawHitsIsEmptyLibrary() {
        XCTAssertEqual(classify(queryIsEmpty: true, rawHitCount: 0, visibleHitCount: 0), .emptyLibrary)
    }

    func testEmptyQueryNotLoadedIsNone() {
        // Loading indicator / error row owns the surface until the library loads.
        XCTAssertEqual(classify(queryIsEmpty: true, loaded: false, rawHitCount: 7, visibleHitCount: 0), .none)
        XCTAssertEqual(classify(queryIsEmpty: true, loaded: false, rawHitCount: 0, visibleHitCount: 0), .none)
    }

    func testQueryWithFilteredOffHitsIsNotTrulyEmpty() {
        XCTAssertEqual(classify(queryIsEmpty: false, rawHitCount: 3, visibleHitCount: 0), .queryFilteredOff)
    }

    func testQueryWithoutRawHitsIsTrulyEmpty() {
        XCTAssertEqual(classify(queryIsEmpty: false, rawHitCount: 0, visibleHitCount: 0), .noSearchHits)
    }

    func testNoResultsAnalyticsGate() {
        // Fires only for a settled search with zero raw hits.
        XCTAssertTrue(ExercisePickerEmptyState.shouldReportNoResults(
            searching: false, rawHitCount: 0, visibleHitCount: 0))
        // Never for filtered-off hits.
        XCTAssertFalse(ExercisePickerEmptyState.shouldReportNoResults(
            searching: false, rawHitCount: 3, visibleHitCount: 0))
        // Never while searching.
        XCTAssertFalse(ExercisePickerEmptyState.shouldReportNoResults(
            searching: true, rawHitCount: 0, visibleHitCount: 0))
        // Never when something is visible.
        XCTAssertFalse(ExercisePickerEmptyState.shouldReportNoResults(
            searching: false, rawHitCount: 0, visibleHitCount: 1))
    }
}
