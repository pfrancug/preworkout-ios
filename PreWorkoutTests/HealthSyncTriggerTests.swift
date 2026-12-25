import XCTest

@testable import PreWorkout

/// Which sync requests around a launch need a sync of their own.
final class HealthSyncTriggerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testRegistrationReportIsCoveredByTheLaunchSync() {
        let change = HealthSyncTrigger.changeDate(
            reportedAt: start.addingTimeInterval(1), observingSince: start, isFirstReport: true
        )
        XCTAssertTrue(HealthSyncTrigger.isCovered(change, byPassStartedAt: start.addingTimeInterval(0.5)))
        XCTAssertFalse(HealthSyncTrigger.isCovered(change, byPassStartedAt: nil))
    }

    func testRealChangeDuringASyncNeedsAnotherOne() {
        let again = HealthSyncTrigger.changeDate(
            reportedAt: start.addingTimeInterval(3), observingSince: start, isFirstReport: false
        )
        XCTAssertFalse(HealthSyncTrigger.isCovered(again, byPassStartedAt: start.addingTimeInterval(1)))
        let late = HealthSyncTrigger.changeDate(
            reportedAt: start.addingTimeInterval(60), observingSince: start, isFirstReport: true
        )
        XCTAssertFalse(HealthSyncTrigger.isCovered(late, byPassStartedAt: start.addingTimeInterval(1)))
    }

    func testOnlyOpeningTheAppSharesARecentSync() {
        let soon = start.addingTimeInterval(2)
        XCTAssertTrue(HealthSyncTrigger.sharesPass(reason: "foreground", passStartedAt: start, now: soon))
        XCTAssertTrue(HealthSyncTrigger.sharesPass(reason: "launch", passStartedAt: start, now: soon))
        XCTAssertFalse(HealthSyncTrigger.sharesPass(reason: "observer", passStartedAt: start, now: soon))
        XCTAssertFalse(HealthSyncTrigger.sharesPass(reason: "manual", passStartedAt: start, now: soon))
        XCTAssertFalse(HealthSyncTrigger.sharesPass(reason: "launch", passStartedAt: nil, now: soon))
        XCTAssertFalse(HealthSyncTrigger.sharesPass(
            reason: "foreground", passStartedAt: start, now: start.addingTimeInterval(60)
        ))
    }
}
