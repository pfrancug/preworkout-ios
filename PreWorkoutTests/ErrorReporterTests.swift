import HealthKit
import XCTest

@testable import PreWorkout

/// Error reports name types and fields, never values, ids or server texts.
final class ErrorReporterTests: XCTestCase {
    private struct Row: Decodable { let weight: Double }

    private func report(_ json: String) throws -> ErrorReporter.Report {
        do {
            _ = try JSONDecoder().decode([String: [Row]].self, from: Data(json.utf8))
        } catch {
            return ErrorReporter.decodingReport(
                error, model: [String: [Row]].self, path: "/people/anna/calendar/entries?from=2026-01-01"
            )
        }
        XCTFail("decoding did not fail")
        return ErrorReporter.Report(summary: "", details: [:])
    }

    func testDecodingReportHidesDictionaryKeysAndValues() throws {
        let mismatch = try report(#"{"2026-12-07":[{"weight":"82 kg"}]}"#)
        XCTAssertEqual(mismatch.details["error"], "typeMismatch")
        XCTAssertEqual(mismatch.details["field"], "{}.[].weight")
        XCTAssertEqual(mismatch.details["path"], "/people/:id/calendar/entries")
        let text = mismatch.fingerprint.joined()
        XCTAssertFalse(text.contains("2026"))
        XCTAssertFalse(text.contains("82"))
        XCTAssertFalse(text.contains("anna"))

        let missing = try report(#"{"2026-12-07":[{}]}"#)
        XCTAssertEqual(missing.details["error"], "keyNotFound")
        XCTAssertEqual(missing.details["field"], "{}.[].weight")
    }

    func testPathTemplateKeepsOnlyRouteWords() {
        XCTAssertEqual(ErrorReporter.template("/people/abc/diary/entries/batch"), "/people/:id/diary/entries/batch")
        XCTAssertEqual(ErrorReporter.template("/exercises/search?q=knee&limit=5"), "/exercises/search")
        XCTAssertEqual(ErrorReporter.template("/exercises/custom-row/aliases"), "/exercises/:id/aliases")
    }

    func testExpectedFailuresAreNotReported() {
        XCTAssertNil(ErrorReporter.describe(URLError(.notConnectedToInternet)))
        XCTAssertNil(ErrorReporter.describe(CancellationError()))
        XCTAssertNil(ErrorReporter.describe(APIError.unauthorized))
        XCTAssertNil(ErrorReporter.describe(APIError.http(status: 401, message: "expired")))
        XCTAssertNil(ErrorReporter.describe(HealthSyncPausedError()))
        XCTAssertNil(ErrorReporter.describe(HKError(.errorDatabaseInaccessible)))
    }

    func testServerMessageIsNotInTheReport() {
        let details = ErrorReporter.describe(APIError.http(status: 422, message: "Weight 82 is wrong"))
        XCTAssertEqual(details, ["error": "http", "status": "422"])
    }
}
