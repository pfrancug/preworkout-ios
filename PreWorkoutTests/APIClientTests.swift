import XCTest

@testable import PreWorkout

private struct Payload: Encodable, Decodable, Equatable {
    var name: String
    var count: Int
}

/// Offline tests for API request construction/encoding only: they exercise
/// `APIClient`'s encoder/decoder and the path/base-URL helpers it builds on,
/// without any server or network call (`APIClient()` only configures a
/// session; nothing here sends a request).
final class APIClientTests: XCTestCase {
    func testEncodeBodyEncodesFieldsAsJSON() throws {
        let data = try APIClient().encodeBody(Payload(name: "anna", count: 3))

        let parsed = try JSONSerialization.jsonObject(with: data)
        let object = try XCTUnwrap(parsed as? [String: Any])
        XCTAssertEqual(try XCTUnwrap(object["name"] as? String), "anna")
        XCTAssertEqual(try XCTUnwrap(object["count"] as? NSNumber).intValue, 3)
    }

    func testEncodeDecodeRoundTrip() throws {
        let client = APIClient()
        let payload = Payload(name: "anna", count: 3)

        let decoded: Payload = try client.decode(try client.encodeBody(payload))

        XCTAssertEqual(decoded, payload)
    }

    func testSegPercentEncodesReservedCharacters() {
        XCTAssertEqual(seg("plain-id_1"), "plain-id_1")
        XCTAssertEqual(seg("a b"), "a%20b")
        XCTAssertEqual(seg("a/b"), "a%2Fb")
    }

    func testServerConfigParseAcceptsOnlyAbsoluteHTTPURLs() {
        XCTAssertNotNil(ServerConfig.parse("https://example.com"))
        XCTAssertNotNil(ServerConfig.parse("http://example.com"))
        XCTAssertNil(ServerConfig.parse("example.com"))
        XCTAssertNil(ServerConfig.parse("://example.com"))
        XCTAssertNil(ServerConfig.parse("ftp://example.com"))
    }

    func testServerConfigParseOverrideRequiresHTTPS() {
        XCTAssertNotNil(ServerConfig.parseOverride("https://example.com"))
        XCTAssertNil(ServerConfig.parseOverride("http://example.com"))
    }
}
