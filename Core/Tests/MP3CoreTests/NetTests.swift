import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MP3Core

final class NetTests: XCTestCase {

    override func tearDown() {
        Net.transport = nil
        Net.offline = false
    }

    func testOfflineStopsEveryRequest() {
        var asked = false
        Net.transport = { _ in asked = true; return Net.Response(status: 200, body: Data()) }
        Net.offline = true
        XCTAssertThrowsError(try Net.get("https://api.deezer.com/search?q=x")) { XCTAssertTrue($0 is Net.OfflineError) }
        XCTAssertFalse(asked)
    }

    func testRequestCarriesMethodHeadersAndBody() throws {
        var seen: URLRequest?
        Net.transport = { r in seen = r; return Net.Response(status: 201, body: Data("{\"a\":1}".utf8)) }
        let r = try Net.request("POST", "https://example.org/x", headers: ["Authorization": "Token t"], body: Data("hi".utf8))
        XCTAssertEqual(seen?.httpMethod, "POST")
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "Authorization"), "Token t")
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "User-Agent"), Net.userAgent)
        XCTAssertEqual(seen?.httpBody, Data("hi".utf8))
        XCTAssertTrue(r.ok)
        XCTAssertEqual((r.json as? [String: Any])?["a"] as? Int, 1)
    }

    func testGetJSONThrowsOnErrorStatus() {
        Net.transport = { _ in Net.Response(status: 404, body: Data("nope".utf8)) }
        XCTAssertThrowsError(try Net.getJSON("https://example.org/missing")) { e in
            XCTAssertEqual((e as? Net.HTTPError)?.status, 404)
        }
    }

    func testEncode() {
        XCTAssertEqual(Net.encode("AC/DC & Friends = 1+1?"), "AC%2FDC%20%26%20Friends%20%3D%201%2B1%3F")
        XCTAssertEqual(Net.encode("Motörhead"), "Mot%C3%B6rhead")
    }
}
