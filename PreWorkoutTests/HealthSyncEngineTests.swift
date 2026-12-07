import XCTest

@testable import PreWorkout

/// Shared Health sync-engine core tests (S2 completion): the retry loop
/// (`HealthSyncEngine.retrying`, via its injected `checkStop` / `exhausted` /
/// `operation` / `sleep` closures — no HealthKit, no network, no real
/// delays), the shared anchored batch limit, the chunked batch-push
/// plumbing (`chunks` / `forEachChunk` scheduling), the cursor-window
/// backfill driver (`runCursorBackfill`: advance-then-save ordering), the
/// shared stop condition (`throwIfStopped`), and the observer-wakeup
/// acknowledgement ordering (`handleObserverWakeup`, S8).
///
/// NOT covered here: the anchored drains (`drainAnchored` / `collectAdded`)
/// are HealthKit-bound (concrete `HKHealthStore`, no injection seam), so no
/// test in this file exercises them and no drain coverage is claimed — they
/// stay verified by static delegation review only. Likewise `sendSteps`
/// (HealthKit statistics) and the observer registration itself
/// (`HKObserverQuery` / background delivery) are HealthKit-bound; only
/// their shared-core drivers are tested. `HealthWeightSync`'s `upload` /
/// `pushDiary` per-chunk loops (inout checkpoint/known-sample mutation over
/// API/HealthKit saves) are not exercised either. The engines' private
/// `retrying` wrappers are not invoked: the `exhausted` closures below
/// replicate each engine's current tail (`HealthSync`: last error, or
/// `CancellationError` when there is none; `HealthWeightSync`: paused error
/// when expired/cancelled/backgrounded, else the last error) with engine
/// state simulated instead of UIKit/HealthKit state. The paused error now
/// lives in the core (`HealthSyncPausedError`), but the adapter closure
/// that produces it is still replicated here, so a local sentinel stands
/// in for that error class.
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

    // MARK: - Batch scheduling (`forEachChunk`)

    func testForEachChunkRunsOperationPerChunkInOrderWithIndexes() async throws {
        let recorder = RetryRecorder()
        try await HealthSyncEngine.forEachChunk(
            of: [1, 2, 3, 4, 5],
            size: 2,
            checkStop: { _ = recorder.recordCheckStopCall() }
        ) { index, chunk in
            recorder.recordChunk(index: index, chunk: chunk)
        }
        XCTAssertEqual(recorder.recordedChunks, [[1, 2], [3, 4], [5]])
        XCTAssertEqual(recorder.chunkIndexes, [0, 1, 2])
        XCTAssertEqual(recorder.checkStopCalls, 3)
    }

    func testForEachChunkOfEmptyInputRunsNothing() async throws {
        let recorder = RetryRecorder()
        try await HealthSyncEngine.forEachChunk(
            of: [Int](),
            size: 200,
            checkStop: { _ = recorder.recordCheckStopCall() }
        ) { index, chunk in
            recorder.recordChunk(index: index, chunk: chunk)
        }
        XCTAssertEqual(recorder.recordedChunks, [])
        XCTAssertEqual(recorder.chunkIndexes, [])
        XCTAssertEqual(recorder.checkStopCalls, 0)
    }

    // Stop landing before the second batch: the first batch ran, the
    // second operation is never called (the per-batch stop check the
    // engines relied on inline).
    func testForEachChunkStopsBeforeBatchWhenCheckStopThrows() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            try await HealthSyncEngine.forEachChunk(
                of: [1, 2, 3, 4],
                size: 2,
                checkStop: {
                    if recorder.recordCheckStopCall() == 2 {
                        throw CancellationError()
                    }
                }
            ) { index, chunk in
                recorder.recordChunk(index: index, chunk: chunk)
            }
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.recordedChunks, [[1, 2]])
        XCTAssertEqual(recorder.chunkIndexes, [0])
        XCTAssertEqual(recorder.checkStopCalls, 2)
    }

    // MARK: - Cursor-window backfill (`runCursorBackfill`)

    // Each window is advanced (sent) before its cursor is saved, and the
    // run stops as soon as the cursor reaches the floor — the steps
    // backfill ordering (send, then persist) from `HealthSync.importSteps`.
    func testRunCursorBackfillSavesAfterEachSuccessfulAdvanceUntilFloor() async throws {
        let recorder = RetryRecorder()
        try await HealthSyncEngine.runCursorBackfill(
            initial: 10,
            floor: 1,
            checkStop: { _ = recorder.recordCheckStopCall() },
            advance: { cursor in
                recorder.recordEvent("advance:\(cursor)")
                return cursor - 3
            },
            saveCursor: { cursor in
                recorder.recordEvent("save:\(cursor)")
            }
        )
        XCTAssertEqual(recorder.events, [
            "advance:10", "save:7",
            "advance:7", "save:4",
            "advance:4", "save:1",
        ])
        XCTAssertEqual(recorder.checkStopCalls, 3)
    }

    func testRunCursorBackfillWithCursorAtOrBelowFloorRunsNothing() async throws {
        let recorder = RetryRecorder()
        try await HealthSyncEngine.runCursorBackfill(
            initial: 1,
            floor: 1,
            checkStop: { _ = recorder.recordCheckStopCall() },
            advance: { cursor in
                recorder.recordEvent("advance:\(cursor)")
                return cursor - 1
            },
            saveCursor: { cursor in
                recorder.recordEvent("save:\(cursor)")
            }
        )
        XCTAssertEqual(recorder.events, [])
        XCTAssertEqual(recorder.checkStopCalls, 0)
    }

    // `advance` returning nil is the adapters' calendar-guard break: the
    // run stops without saving a cursor for the un-sent window.
    func testRunCursorBackfillStopsOnNilAdvanceWithoutSaving() async throws {
        let recorder = RetryRecorder()
        try await HealthSyncEngine.runCursorBackfill(
            initial: 5,
            floor: 0,
            checkStop: { _ = recorder.recordCheckStopCall() },
            advance: { cursor in
                recorder.recordEvent("advance:\(cursor)")
                return cursor == 5 ? 4 : nil
            },
            saveCursor: { cursor in
                recorder.recordEvent("save:\(cursor)")
            }
        )
        XCTAssertEqual(recorder.events, ["advance:5", "save:4", "advance:4"])
        XCTAssertEqual(recorder.checkStopCalls, 2)
    }

    // A failed window propagates and is not saved (it will be re-sent next
    // run); windows saved before the failure stay saved.
    func testRunCursorBackfillPropagatesAdvanceFailureWithoutSavingThatWindow() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            try await HealthSyncEngine.runCursorBackfill(
                initial: 10,
                floor: 0,
                checkStop: { _ = recorder.recordCheckStopCall() },
                advance: { cursor in
                    recorder.recordEvent("advance:\(cursor)")
                    if cursor == 7 {
                        throw RetrySentinelError.permanent
                    }
                    return cursor - 3
                },
                saveCursor: { cursor in
                    recorder.recordEvent("save:\(cursor)")
                }
            )
        } catch {
            thrown = error
        }
        XCTAssertEqual(thrown as? RetrySentinelError, RetrySentinelError.permanent)
        XCTAssertEqual(recorder.events, ["advance:10", "save:7", "advance:7"])
    }

    func testRunCursorBackfillStopsBeforeWindowWhenCheckStopThrows() async throws {
        let recorder = RetryRecorder()
        var thrown: Error?
        do {
            try await HealthSyncEngine.runCursorBackfill(
                initial: 10,
                floor: 0,
                checkStop: {
                    if recorder.recordCheckStopCall() == 2 {
                        throw CancellationError()
                    }
                },
                advance: { cursor in
                    recorder.recordEvent("advance:\(cursor)")
                    return cursor - 3
                },
                saveCursor: { cursor in
                    recorder.recordEvent("save:\(cursor)")
                }
            )
        } catch {
            thrown = error
        }
        XCTAssertTrue(thrown is CancellationError, "expected CancellationError, got \(String(describing: thrown))")
        XCTAssertEqual(recorder.events, ["advance:10", "save:7"])
        XCTAssertEqual(recorder.checkStopCalls, 2)
    }

    // MARK: - Stop condition & observer wakeup

    func testThrowIfStoppedThrowsCancellationOnlyWhenStopped() {
        XCTAssertNoThrow(try HealthSyncEngine.throwIfStopped(false))
        XCTAssertThrowsError(try HealthSyncEngine.throwIfStopped(true)) { error in
            XCTAssertTrue(error is CancellationError, "expected CancellationError, got \(error)")
        }
    }

    // S8: the completion handler runs first (promptly); only with no
    // error does the wake action (full sync) follow.
    func testHandleObserverWakeupCompletesBeforeWakingWithoutError() {
        let recorder = RetryRecorder()
        HealthSyncEngine.handleObserverWakeup(
            error: nil,
            completion: { recorder.recordEvent("completion") }
        ) {
            recorder.recordEvent("wake")
        }
        XCTAssertEqual(recorder.events, ["completion", "wake"])
    }

    func testHandleObserverWakeupCompletesWithoutWakingOnError() {
        let recorder = RetryRecorder()
        HealthSyncEngine.handleObserverWakeup(
            error: RetrySentinelError.permanent,
            completion: { recorder.recordEvent("completion") }
        ) {
            recorder.recordEvent("wake")
        }
        XCTAssertEqual(recorder.events, ["completion"])
    }
}

/// Sentinel errors for the retry tests above. `.paused` stands in for the
/// paused error class (`HealthSyncPausedError` in the shared core, produced
/// by `HealthWeightSync`'s adapter tail); `.permanent` is any non-transient error.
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
    private var chunkIndexesStorage: [Int] = []
    private var chunksStorage: [[Int]] = []
    private var eventsStorage: [String] = []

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

    var chunkIndexes: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return chunkIndexesStorage
    }

    var recordedChunks: [[Int]] {
        lock.lock()
        defer { lock.unlock() }
        return chunksStorage
    }

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return eventsStorage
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

    func recordChunk(index: Int, chunk: [Int]) {
        lock.lock()
        defer { lock.unlock() }
        chunkIndexesStorage.append(index)
        chunksStorage.append(chunk)
    }

    func recordEvent(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        eventsStorage.append(event)
    }
}
