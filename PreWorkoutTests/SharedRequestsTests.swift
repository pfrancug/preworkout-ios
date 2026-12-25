import XCTest

@testable import PreWorkout

/// Identical reads share a request, but never across a write or an account.
final class SharedRequestsTests: XCTestCase {
    /// Counts requests; each one waits until `open` is called.
    private actor Server {
        private(set) var requests = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func answer() async -> Int {
            requests += 1
            let number = requests
            await withCheckedContinuation { waiting.append($0) }
            return number
        }

        func open() {
            for continuation in waiting { continuation.resume() }
            waiting = []
        }

        func waitForRequests(_ count: Int) async {
            while requests < count { await Task.yield() }
        }
    }

    private typealias Requests = SharedRequests<Int>

    /// Local copies of these go into the tasks, which cannot capture the test case.
    private let diary = Requests.Key(token: "a", path: "/diary", etag: nil)

    func testReadersOfOneRequestGetTheSameAnswer() async throws {
        let server = Server()
        let requests = Requests()
        let key = diary
        let first = Task { try await requests.value(for: key) { await server.answer() } }
        await server.waitForRequests(1)
        let second = Task { try await requests.value(for: key) { await server.answer() } }
        // Long enough for the second reader to join.
        try await Task.sleep(for: .milliseconds(100))
        await server.open()
        let answers = [try await first.value, try await second.value]
        XCTAssertEqual(answers, [1, 1])
        let count = await server.requests
        XCTAssertEqual(count, 1)
    }

    func testReadAfterAWriteStartsANewRequest() async throws {
        let server = Server()
        let requests = Requests()
        let key = diary
        let before = Task { try await requests.value(for: key) { await server.answer() } }
        await server.waitForRequests(1)
        requests.forget()
        let after = Task { try await requests.value(for: key) { await server.answer() } }
        await server.waitForRequests(2)
        await server.open()
        let answers = [try await before.value, try await after.value]
        XCTAssertEqual(answers, [1, 2])
    }

    func testAnotherAccountOrETagDoesNotShare() async throws {
        let server = Server()
        let requests = Requests()
        let keys = [
            diary,
            Requests.Key(token: "b", path: "/diary", etag: nil),
            Requests.Key(token: "a", path: "/diary", etag: "1"),
        ]
        let tasks = keys.map { key in
            Task { try await requests.value(for: key) { await server.answer() } }
        }
        await server.waitForRequests(3)
        await server.open()
        for task in tasks { _ = try await task.value }
        let count = await server.requests
        XCTAssertEqual(count, 3)
    }

    func testCancelledReaderDoesNotCancelTheOthers() async throws {
        let server = Server()
        let requests = Requests()
        let key = diary
        let leaving = Task { try await requests.value(for: key) { await server.answer() } }
        await server.waitForRequests(1)
        let staying = Task {
            try await requests.value(for: key) {
                XCTFail("a second request was made")
                return 0
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        leaving.cancel()
        await server.open()
        let answer = try await staying.value
        XCTAssertEqual(answer, 1)
    }

    func testAFinishedRequestIsNotReused() async throws {
        let requests = Requests()
        let key = diary
        let first = try await requests.value(for: key) { 1 }
        let second = try await requests.value(for: key) { 2 }
        XCTAssertEqual([first, second], [1, 2])
    }
}
