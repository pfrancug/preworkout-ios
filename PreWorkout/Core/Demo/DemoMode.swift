#if DEBUG
import Foundation

/// Sample data for the screenshot run (`-uiDemo`): the app starts signed in and
/// every request is answered here, so no account or server is involved. Debug
/// builds only.
enum DemoMode {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-uiDemo") }

    /// Call before anything reads the server address.
    @MainActor
    static func prepare() {
        guard isOn else { return }
        // Every run starts the same: nothing left from the one before.
        DiskCache.clearAll()
        LiveStore.deleteAllLocalSessions()
        ServerConfig.setOverride(URL(string: "https://demo.invalid"))
    }
}

extension DemoMode {
    /// Keeps what failed beside the screenshots: the app's screens don't say.
    static func note(_ text: String) {
        guard isOn, let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("problems.txt")
        let earlier = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (earlier + text + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

final class DemoServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "demo.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path.replacingOccurrences(of: "/api/v1", with: "")
        let body = request.httpMethod == "GET" ? Self.answer(path) : [String: Any]()
        let data = (try? JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)) ?? Data()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])
        guard let response else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func day(_ back: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: -back, to: Date()) ?? Date()
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
    }

    private static var exerciseList: [[String: Any]] {
        [
            ["id": "bench", "name": "Bench press", "modality": "gym", "category": "push", "measurement": "reps_weight"],
            ["id": "pullup", "name": "Pull-up", "modality": "calisthenics", "category": "pull", "measurement": "reps"],
            ["id": "plank", "name": "Plank", "modality": "calisthenics", "category": "core", "measurement": "hold"],
        ]
    }

    private static func sets(_ reps: Int, _ kg: Double?) -> [[String: Any]] {
        (0..<3).map { index in
            var set: [String: Any] = ["reps": reps - index]
            if let kg { set["weightKg"] = kg }
            return set
        }
    }

    private static func workout(_ id: String, _ back: Int, _ title: String) -> [String: Any] {
        [
            "id": id, "date": day(back), "title": title, "durationMin": 52, "rpe": 7.5, "notes": "",
            "exercises": [
                ["id": id + "-1", "exerciseId": "bench", "sets": sets(8, 60)],
                ["id": id + "-2", "exerciseId": "pullup", "sets": sets(10, nil)],
            ],
        ]
    }

    private static func summary(_ id: String, _ back: Int, _ title: String) -> [String: Any] {
        [
            "id": id, "date": day(back), "title": title, "durationMin": 52, "rpe": 7.5,
            "exerciseCount": 2, "setCount": 6, "exerciseNames": ["Bench press", "Pull-up"],
        ]
    }

    static func answer(_ path: String) -> Any {
        let user: [String: Any] = ["id": "demo", "name": "Demo", "appleLinked": true, "isAdmin": false]
        let person: [String: Any] = [
            "id": "p1", "isOwner": true, "createdAt": "2026-01-01", "name": "Alex", "lastName": "",
            "age": "34", "height": "180", "sex": "male", "weight": "80",
        ]
        if path == "/auth/session" { return ["required": true, "authenticated": true, "user": user] }
        if path == "/people" { return [person] }
        if path == "/exercises" { return exerciseList }
        if path == "/exercises/hidden" { return ["ids": [String]()] }
        // Before the workouts below: health paths end the same way.
        if path.contains("/health/") { return [Any]() }
        // Both are keyed by day.
        if path.hasSuffix("/calendar/entries") || path.hasSuffix("/calendar/notes") { return [String: Any]() }
        if path.hasSuffix("/settings") {
            return ["name": "Alex", "age": "34", "height": "180", "sex": "male", "weight": "80"]
        }
        if path.hasSuffix("/diary") {
            return (0..<30).map { back -> [String: Any] in
                [
                    "id": back + 1, "date": day(back), "weight": 80 + Double(back % 5) * 0.3,
                    "kcal": 2300 - (back % 4) * 90, "protein": 150, "fat": 70, "carbs": 260,
                ]
            }
        }
        if path.hasSuffix("/goals") { return ["kcal": 2400, "protein": 160, "fat": 75, "carbs": 270] }
        if path.hasSuffix("/workouts") {
            return [summary("w1", 2, "Upper body"), summary("w2", 6, "Upper body"), summary("w3", 11, "Full body")]
        }
        if path.hasSuffix("/workouts/w1") { return workout("w1", 2, "Upper body") }
        if path.hasSuffix("/workouts/w2") { return workout("w2", 6, "Upper body") }
        if path.hasSuffix("/workouts/w3") { return workout("w3", 11, "Full body") }
        return [Any]()
    }
}
#endif
