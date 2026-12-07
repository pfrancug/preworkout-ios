import XCTest

@testable import PreWorkout

/// Shared Health retry policy: attempt/delay sequencing and transient
/// classification (extracted from both engines in the S2 slice).
final class HealthRetryTests: XCTestCase {
    func testAttemptAndDelaySequencing() {
        XCTAssertEqual(HealthRetry.maxAttempts, 3)
        XCTAssertEqual(HealthRetry.delaysNanoseconds, [400_000_000, 800_000_000, 1_600_000_000])
        XCTAssertEqual(HealthRetry.delayNanoseconds(afterFailedAttempt: 1), 400_000_000)
        XCTAssertEqual(HealthRetry.delayNanoseconds(afterFailedAttempt: 2), 800_000_000)
        XCTAssertNil(HealthRetry.delayNanoseconds(afterFailedAttempt: 3))
        XCTAssertNil(HealthRetry.delayNanoseconds(afterFailedAttempt: 0))
    }

    func testTransientURLErrors() {
        XCTAssertTrue(HealthRetry.isTransient(URLError(.timedOut)))
        XCTAssertTrue(HealthRetry.isTransient(URLError(.notConnectedToInternet)))
        XCTAssertTrue(HealthRetry.isTransient(URLError(.cannotFindHost)))
        XCTAssertFalse(HealthRetry.isTransient(URLError(.cancelled)))
        XCTAssertFalse(HealthRetry.isTransient(URLError(.badURL)))
    }

    func testTransientHTTPStatuses() {
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 503, message: "busy")))
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 429, message: "slow down")))
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 408, message: "timeout")))
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 425, message: "too early")))
        XCTAssertFalse(HealthRetry.isTransient(APIError.http(status: 404, message: "missing")))
        XCTAssertFalse(HealthRetry.isTransient(APIError.http(status: 400, message: "bad")))
        XCTAssertFalse(HealthRetry.isTransient(APIError.http(status: 500, message: "query failed")))
    }

    func testTransientLockedDatabase() {
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 500, message: "SQLITE_BUSY")))
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 503, message: "database is locked")))
        XCTAssertTrue(HealthRetry.isTransient(APIError.http(status: 500, message: "hrana stream ended")))
    }
}
