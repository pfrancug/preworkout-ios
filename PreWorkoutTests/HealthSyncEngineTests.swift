import XCTest

@testable import PreWorkout

/// Shared Health sync-engine core tests (S2 slice): the retry loop
/// (`HealthSyncEngine.retrying`, via its injected `checkStop` / `exhausted` /
/// `operation` / `sleep` closures — no HealthKit, no network, no real
/// delays), the shared anchored batch limit, and the chunked batch-push
/// plumbing (`chunks`) extracted from both engines.
///
/// NOT covered here: the anchored drains (`drainAnchored` / `collectAdded`)
/// are HealthKit-bound (concrete `HKHealthStore`, no injection seam), so no
/// test in this file exercises them and no drain coverage is claimed — they
/// stay verified by static delegation review only. Likewise the engines'
/// private `retrying` wrappers are not invoked: the `exhausted` closures
/// below replicate each engine's current tail (`HealthSync`: last error, or
/// `CancellationError` when there is none; `HealthWeightSync`: paused error
/// when expired/cancelled/backgrounded, else the last error) with engine
/// state simulated instead of UIKit/HealthKit state. `HealthWeightSync`'s
/// private `SyncPausedError` is unreachable from tests, so a local sentinel
/// stands in for that error class.
final class HealthSyncEngineTests: XCTestCase {
    func testAnchoredBatchLimitMatchesFormerEngineConstants() {
        XCTAssertEqual(HealthSyncEngine.batchLimit, 500)
    }

    func testChunksSplitIntoConsecutiveBatches() {
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1, 2, 3, 4, 5], size: 2), [[1, 2], [3, 4], [5]])
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1, 2, 3, 4], size: 2), [[1, 2], [3, 4]])
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1], size: 100), [[1]])
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1, 2, 3], size: 1), [[1], [2], [3]])
    }

    func testChunksOfEmptyInputIsEmpty() {
        XCTAssertEqual(HealthSyncEngine.chunks(of: [Int](), size: 200), [])
    }

    func testChunksWithNonPositiveSizeIsEmpty() {
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1, 2, 3], size: 0), [])
        XCTAssertEqual(HealthSyncEngine.chunks(of: [1, 2, 3], size: -1), [])
    }

    // MARK: - Retrying loop

    func testRetryingReturnsOnFirstAttemptSuccess() async throws {
        let recorder = RetryRecorder()
        let result = try await HealthSyncEngine.retrying(
            checkStop: { _ = recorder.recordCheckStopCall() },
            exhausted: { error in
                recorder.recordExhaustedCall()
                return error ?? CancellationError()
            },
            operation: {
                _ = recorder.recordOperationCall()
                return "ok"
            },
            sleep: { recorder.recordDelay($0) }
        )
        XCTAssertEqual(result, "ok")
        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.checkStopCalls, 1)
        XCTAssertEqual(recorder.delays, [])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    func testRetryingSucceedsAfterOneTransientFailureWithFirstBackoffDelay() async throws {
        let recorder = RetryRecorder()
        let result = try await HealthSyncEngine.retrying(
            checkStop: { _ = recorder.recordCheckStopCall() },
            exhausted: { error in
                recorder.recordExhaustedCall()
                return error ?? CancellationError()
            },
            operation: {
                if recorder.recordOperationCall() == 1 {
                    throw URLError(.timedOut)
                }
                return "recovered"
            },
            sleep: { recorder.recordDelay($0) }
        )
        XCTAssertEqual(result, "recovered")
        XCTAssertEqual(recorder.operationCalls, 2)
        XCTAssertEqual(recorder.delays, [400_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    func testRetryingSucceedsAfterTwoTransientFailuresWithFullBackoffSequence() async throws {
        let recorder = RetryRecorder()
        let result = try await HealthSyncEngine.retrying(
            checkStop: { _ = recorder.recordCheckStopCall() },
            exhausted: { error in
                recorder.recordExhaustedCall()
                return error ?? CancellationError()
            },
            operation: {
                if recorder.recordOperationCall() < 3 {
                    throw URLError(.timedOut)
                }
                return "recovered"
            },
            sleep: { recorder.recordDelay($0) }
        )
        XCTAssertEqual(result, "recovered")
        XCTAssertEqual(recorder.operationCalls, 3)
        XCTAssertEqual(recorder.delays, [400_000_000, 800_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    func testRetryingThrowsNonTransientErrorImmediately() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: { () async throws -> String in
                    _ = recorder.recordOperationCall()
                    throw RetrySentinelError.permanent
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertEqual(thrown as? RetrySentinelError, RetrySentinelError.permanent)
        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.delays, [])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    func testRetryingRethrowsCancellationErrorFromOperationImmediately() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: { () async throws -> String in
                    _ = recorder.recordOperationCall()
                    throw CancellationError()
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.delays, [])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    func testRetryingRethrowsCancellationErrorAfterTransientFailureWithoutExhaustedTail() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: { () async throws -> String in
                    if recorder.recordOperationCall() == 1 {
                        throw URLError(.timedOut)
                    }
                    throw CancellationError()
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.operationCalls, 2)
        XCTAssertEqual(recorder.delays, [400_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    // `checkStop` throwing before an attempt (both engines throw
    // `CancellationError` there: `HealthSync` when stopped, `HealthWeightSync`
    // when expired/cancelled) propagates directly — the operation is not
    // called for that attempt and the `exhausted` tail is not consulted.
    func testRetryingDoesNotCallOperationWhenCheckStopThrowsBeforeFirstAttempt() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: {
                    _ = recorder.recordCheckStopCall()
                    throw CancellationError()
                },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: {
                    _ = recorder.recordOperationCall()
                    return "unreached"
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.checkStopCalls, 1)
        XCTAssertEqual(recorder.operationCalls, 0)
        XCTAssertEqual(recorder.delays, [])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    // Expiry landing after the first failed attempt: the next attempt's
    // `checkStop` stops the loop before the operation runs again.
    func testRetryingStopsBeforeRetryWhenCheckStopThrowsOnSecondCall() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: {
                    if recorder.recordCheckStopCall() == 2 {
                        throw CancellationError()
                    }
                },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: {
                    if recorder.recordOperationCall() == 1 {
                        throw URLError(.timedOut)
                    }
                    return "recovered"
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.checkStopCalls, 2)
        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.delays, [400_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    // Cancellation landing during the backoff wait: the production `sleep`
    // default (`Task.sleep`) throws `CancellationError` there, and the loop
    // propagates it without further attempts or the `exhausted` tail.
    func testRetryingPropagatesCancellationThrownBySleep() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: { () async throws -> String in
                    _ = recorder.recordOperationCall()
                    throw URLError(.timedOut)
                },
                sleep: { delay in
                    recorder.recordDelay(delay)
                    throw CancellationError()
                }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.delays, [400_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 0)
    }

    // `HealthSync` tail shape (`HealthSync.swift` `exhausted` closure): last
    // error, or `CancellationError` when there is none. After three transient
    // failures the last error is non-nil, so the third failure surfaces.
    func testRetryingExhaustionWithHealthSyncTailSurfacesLastTransientError() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    return error ?? CancellationError()
                },
                operation: { () async throws -> String in
                    let attempt = recorder.recordOperationCall()
                    let code: URLError.Code = attempt == 1
                        ? .timedOut
                        : (attempt == 2 ? .notConnectedToInternet : .cannotFindHost)
                    throw URLError(code)
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertEqual((thrown as? URLError)?.code, URLError.Code.cannotFindHost)
        XCTAssertEqual(recorder.operationCalls, 3)
        XCTAssertEqual(recorder.delays, [400_000_000, 800_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 1)
    }

    // `HealthWeightSync` tail shape (`HealthWeightSync.swift` `exhausted`
    // closure): expired/cancelled/backgrounded -> paused error, else last
    // error. `expireFlag` is simulated by `simulatedExpired` and
    // `isInForeground` by `simulatedInForeground`; `Task.isCancelled` is kept
    // as in the engine. Expiry during the final attempt reaches this tail
    // (an earlier expiry is stopped by `checkStop` instead).
    func testRetryingExhaustionWithExpiredHealthWeightTailSurfacesPausedError() async throws {
        let recorder = RetryRecorder()
        let simulatedExpired = true
        let simulatedInForeground = true
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    if simulatedExpired || Task.isCancelled || !simulatedInForeground {
                        return RetrySentinelError.paused
                    }
                    return error!
                },
                operation: { () async throws -> String in
                    _ = recorder.recordOperationCall()
                    throw URLError(.timedOut)
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertEqual(thrown as? RetrySentinelError, RetrySentinelError.paused)
        XCTAssertEqual(recorder.operationCalls, 3)
        XCTAssertEqual(recorder.delays, [400_000_000, 800_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 1)
    }

    func testRetryingExhaustionWithUnexpiredHealthWeightTailSurfacesLastTransientError() async throws {
        let recorder = RetryRecorder()
        let simulatedExpired = false
        let simulatedInForeground = true
        var thrown: Error?
        do {
            _ = try await HealthSyncEngine.retrying(
                checkStop: { _ = recorder.recordCheckStopCall() },
                exhausted: { error in
                    recorder.recordExhaustedCall()
                    if simulatedExpired || Task.isCancelled || !simulatedInForeground {
                        return RetrySentinelError.paused
                    }
                    return error!
                },
                operation: { () async throws -> String in
                    _ = recorder.recordOperationCall()
                    throw URLError(.timedOut)
                },
                sleep: { recorder.recordDelay($0) }
            )
        } catch {
            thrown = error
        }
        XCTAssertEqual((thrown as? URLError)?.code, URLError.Code.timedOut)
        XCTAssertEqual(recorder.operationCalls, 3)
        XCTAssertEqual(recorder.delays, [400_000_000, 800_000_000])
        XCTAssertEqual(recorder.exhaustedCalls, 1)
    }
}

/// Sentinel errors for the retry tests above. `.paused` stands in for the
/// paused error class (`HealthWeightSync`'s private `SyncPausedError` is
/// unreachable from tests); `.permanent` is any non-transient error.
private enum RetrySentinelError: Error, Equatable {
    case permanent
    case paused
}

/// Thread-safe call/delay recorder for the injected retry closures
/// (the non-isolated `operation`/`sleep` closures may run off the main
/// actor; the retry loop itself awaits them sequentially).
private final class RetryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var operationCallsStorage = 0
    private var delaysStorage: [UInt64] = []
    private var checkStopCallsStorage = 0
    private var exhaustedCallsStorage = 0

    var operationCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return operationCallsStorage
    }

    var delays: [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return delaysStorage
    }

    var checkStopCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return checkStopCallsStorage
    }

    var exhaustedCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return exhaustedCallsStorage
    }

    func recordOperationCall() -> Int {
        lock.lock()
        defer { lock.unlock() }
        operationCallsStorage += 1
        return operationCallsStorage
    }

    func recordDelay(_ delay: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        delaysStorage.append(delay)
    }

    func recordCheckStopCall() -> Int {
        lock.lock()
        defer { lock.unlock() }
        checkStopCallsStorage += 1
        return checkStopCallsStorage
    }

    func recordExhaustedCall() {
        lock.lock()
        defer { lock.unlock() }
        exhaustedCallsStorage += 1
    }
}
