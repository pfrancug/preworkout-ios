import XCTest

@testable import PreWorkout

/// Pure server-collections -> local hidden-datasets mapping (NOW-5).
final class ExerciseCollectionsTests: XCTestCase {
    private let known: Set<String> = ["calisthenics", "gym", "custom", "other"]

    func testNilKeepsCurrentLocalState() {
        let current: Set<String> = ["gym", "other", "stale-key"]
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(serverCollections: nil, knownKeys: known, currentHidden: current),
            current
        )
    }

    func testEmptyMeansAllEnabled() {
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(serverCollections: [], knownKeys: known, currentHidden: []),
            []
        )
        // The server cannot express the iOS-only `other` dataset: its local
        // state is preserved instead of being forced on.
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(serverCollections: [], knownKeys: known, currentHidden: ["gym", "other"]),
            ["other"]
        )
    }

    func testSubsetHidesExactlyTheUnselected() {
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(
                serverCollections: ["calisthenics"], knownKeys: known, currentHidden: []
            ),
            ["gym", "custom"]
        )
        // The server token `free-exercise-db` is the iOS `gym` dataset.
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(
                serverCollections: ["free-exercise-db", "custom"], knownKeys: known, currentHidden: ["other"]
            ),
            ["calisthenics", "other"]
        )
    }

    func testUnknownServerKeysAreIgnored() {
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(
                serverCollections: ["calisthenics", "unknown-dataset"], knownKeys: known, currentHidden: []
            ),
            ["gym", "custom"]
        )
        XCTAssertEqual(
            ExerciseCollections.hiddenDatasets(
                serverCollections: ["unknown-dataset"], knownKeys: known, currentHidden: []
            ),
            ["calisthenics", "gym", "custom"]
        )
    }

    func testServerCollectionsFromHiddenSet() {
        XCTAssertEqual(ExerciseCollections.serverCollections(hiddenDatasets: []),
                       ["free-exercise-db", "calisthenics", "custom"])
        XCTAssertEqual(ExerciseCollections.serverCollections(hiddenDatasets: ["gym"]),
                       ["calisthenics", "custom"])
        XCTAssertEqual(ExerciseCollections.serverCollections(hiddenDatasets: ["calisthenics", "gym", "custom", "other"]),
                       [])
    }
}
