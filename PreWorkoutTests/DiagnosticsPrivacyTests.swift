import XCTest

@testable import PreWorkout

/// Opt-out default and the pure scrubbing rules applied before anything is sent.
final class DiagnosticsPrivacyTests: XCTestCase {
    func testDiagnosticsAreOnUntilTurnedOff() throws {
        let suite = "DiagnosticsPrivacyTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(Diagnostics.isEnabled(in: defaults))
        defaults.set(false, forKey: Diagnostics.enabledKey)
        XCTAssertFalse(Diagnostics.isEnabled(in: defaults))
        defaults.set(true, forKey: Diagnostics.enabledKey)
        XCTAssertTrue(Diagnostics.isEnabled(in: defaults))
    }

    func testAnalyticsDropsTypedSearchText() {
        XCTAssertEqual(
            Analytics.sanitized(["query": "my knee", "queryLength": "6-10"]),
            ["queryLength": "6-10"])
    }

    func testURLLosesQueryAndRecordIds() {
        XCTAssertEqual(
            SentryBootstrap.scrubURL(
                "https://api1.example.com/api/v1/people/0f8fad5b-d9cb-469f-a165-70867728950e/days/2026-01-02?person=abc#x"),
            "https://api1.example.com/api/v1/people/:id/days/:id")
        XCTAssertEqual(SentryBootstrap.scrubURL("/api/workouts/42"), "/api/workouts/:id")
        XCTAssertEqual(SentryBootstrap.scrubURL("https://example.com"), "https://example.com")
    }

    func testFreeTextURLsAndUUIDsAreScrubbed() {
        XCTAssertEqual(
            SentryBootstrap.scrubText("GET https://example.com/api/exercises/custom-12?q=a failed"),
            "GET https://example.com/api/exercises/:id failed")
        XCTAssertEqual(
            SentryBootstrap.scrubText("missing 0F8FAD5B-D9CB-469F-A165-70867728950E"),
            "missing :id")
        XCTAssertEqual(SentryBootstrap.redactedText("weight: 82 kg"), "[redacted]")
    }

    func testBreadcrumbDataIsScrubbed() {
        let cleaned = SentryBootstrap.scrubURLFields([
            "url": "https://example.com/api/workouts/42",
            "http.query": "person=abc",
            "status_code": 200,
        ])
        XCTAssertEqual(cleaned["url"] as? String, "https://example.com/api/workouts/:id")
        XCTAssertNil(cleaned["http.query"])
        XCTAssertEqual(cleaned["status_code"] as? Int, 200)
    }

    func testHealthKeysAreRedactedAtAnyDepth() {
        let cleaned = SentryBootstrap.scrubDictionary([
            "bodyMass": 82,
            "request": ["kcal": 2000, "screen": "today"],
        ])
        XCTAssertEqual(cleaned["bodyMass"] as? String, "[redacted]")
        let nested = cleaned["request"] as? [String: Any]
        XCTAssertEqual(nested?["kcal"] as? String, "[redacted]")
        XCTAssertEqual(nested?["screen"] as? String, "today")
    }
}
