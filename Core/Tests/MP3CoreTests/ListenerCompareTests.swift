// Port of ListenerCompareTest.java, plus a whole comparison against stubbed MusicBrainz / ListenBrainz answers.
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MP3Core

final class ListenerCompareTests: XCTestCase {

    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("compare-\(UUID().uuidString)")
    }

    override func tearDown() {
        Net.transport = nil
        Net.offline = false
        try? FileManager.default.removeItem(at: dir)
    }

    private func object(_ s: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]) ?? [:]
    }

    private func num(_ o: [String: Any]?, _ k: String) -> Double {
        (o?[k] as? NSNumber)?.doubleValue ?? (o?[k] as? Double) ?? Double((o?[k] as? Int) ?? -1)
    }

    func testNormalDistribution() {
        XCTAssertEqual(0.5, ListenerCompare.phi(0), accuracy: 1e-7)
        XCTAssertEqual(0.8413447, ListenerCompare.phi(1), accuracy: 1e-6)
        XCTAssertEqual(0.0227501, ListenerCompare.phi(-2), accuracy: 1e-6)
        XCTAssertEqual(1.959964, ListenerCompare.phiInv(0.975), accuracy: 1e-4)
        XCTAssertEqual(-1.644854, ListenerCompare.phiInv(0.05), accuracy: 1e-4)
    }

    func testFitMatchesAverageAndBiggestFan() throws {
        // Radiohead on ListenBrainz in 2026: 16,610 listeners, 626,007 listens, biggest fan 8,347
        let f = try XCTUnwrap(ListenerCompare.fit(16610, 626007, 8347))
        XCTAssertEqual(626007 / 16610.0, exp(f.mu + f.sigma * f.sigma / 2), accuracy: 0.01)
        let z = ListenerCompare.phiInv(1 - 1.0 / (2 * 16610))
        XCTAssertEqual(8347, exp(f.mu + f.sigma * z), accuracy: 1)
        let median = Int(exp(f.mu).rounded())
        XCTAssertTrue(median >= 5 && median <= 15, "typical listener \(median)")
        XCTAssertNil(ListenerCompare.fit(1, 10, 10))
        XCTAssertNil(ListenerCompare.fit(100, 0, 0))
    }

    func testPlaceAmongListeners() throws {
        let top = [8347, 6001, 5713, 4000, 3366, 3028, 2980]
        // inside the listed top fans: an exact place
        var r = try XCTUnwrap(ListenerCompare.place(5800, 16610, 626007, top))
        XCTAssertEqual(3, r["rank"] as? Int)
        XCTAssertLessThan(num(r, "top"), 0.1)
        // a big fan below the list: estimated, small share
        r = try XCTUnwrap(ListenerCompare.place(400, 16610, 626007, top))
        XCTAssertEqual(0, r["rank"] as? Int)
        XCTAssertTrue(num(r, "top") > 0.05 && num(r, "top") < 10, "top \(num(r, "top"))")
        // a few plays: below the middle
        let few = ListenerCompare.place(2, 16610, 626007, top)
        XCTAssertGreaterThan(num(few, "top"), 50)
        // more plays, better place
        XCTAssertLessThan(num(ListenerCompare.place(100, 16610, 626007, top), "top"),
                          num(ListenerCompare.place(20, 16610, 626007, top), "top"))
        // never fewer listeners ahead than the listed ones
        let justBelow = ListenerCompare.place(2979, 16610, 626007, top)
        XCTAssertGreaterThanOrEqual(num(justBelow, "top"), 100.0 * Double(top.count + 1) / 16611 - 1e-9)
        XCTAssertNil(ListenerCompare.place(0, 16610, 626007, top))
        XCTAssertNil(ListenerCompare.place(5, 0, 0, []))
    }

    func testRangeForYear() {
        XCTAssertEqual("this_year", ListenerCompare.range(2026, 2026))
        XCTAssertEqual("year", ListenerCompare.range(2025, 2026))
        XCTAssertNil(ListenerCompare.range(2024, 2026))
        XCTAssertNil(ListenerCompare.range(2027, 2026))
    }

    func testArtistSearchNeedsTheSameName() {
        let search = object("{\"artists\":["
            + "{\"id\":\"x1\",\"score\":100,\"name\":\"Sigur Rós\",\"aliases\":[{\"name\":\"Sigur Ros\"}]},"
            + "{\"id\":\"x2\",\"score\":80,\"name\":\"Sigur\"}]}")
        XCTAssertEqual("x1", ListenerCompare.pickArtist(search, "Sigur Ros"))
        XCTAssertEqual("x1", ListenerCompare.pickArtist(search, "sigur rós"))
        XCTAssertEqual("", ListenerCompare.pickArtist(search, "Sigur"), "low score is not trusted")
        let alias = object("{\"artists\":[{\"id\":\"y\",\"score\":95,\"name\":\"Beyoncé\",\"aliases\":[{\"name\":\"Beyonce Knowles\"}]}]}")
        XCTAssertEqual("y", ListenerCompare.pickArtist(alias, "Beyonce Knowles"))
        XCTAssertEqual("", ListenerCompare.pickArtist([:], "A"))
        XCTAssertEqual("andthegang", ListenerCompare.norm("& The Gang!"))
    }

    func testListenBrainzLookup() {
        XCTAssertEqual("m1", ListenerCompare.pickLookup(object(
            "{\"artist_credit_name\":\"Radiohead\",\"artist_mbids\":[\"m1\"],\"recording_name\":\"Creep\"}"), "radiohead"))
        XCTAssertEqual("", ListenerCompare.pickLookup(object(
            "{\"artist_credit_name\":\"Someone Else\",\"artist_mbids\":[\"m2\"]}"), "Radiohead"))
        XCTAssertEqual("", ListenerCompare.pickLookup([:], "Radiohead"))
    }

    func testStatsAnswerKeepsNoUserNames() throws {
        let payload = object("{\"artist_name\":\"Radiohead\",\"total_user_count\":16610,\"total_listen_count\":626007,"
            + "\"listeners\":[{\"user_name\":\"b\",\"listen_count\":6001},{\"user_name\":\"a\",\"listen_count\":8347}]}")
        let s = ListenerCompare.strip(payload)
        XCTAssertFalse((Library.jsonText(s) ?? "").contains("user_name"))
        XCTAssertEqual(2, (s["listeners"] as? [Any])?.count)
        let r = try XCTUnwrap(ListenerCompare.fromStats("Radiohead", 7000, s))
        XCTAssertEqual(2, r["rank"] as? Int)
        XCTAssertEqual(16610, r["listeners"] as? Int)
        XCTAssertEqual(7000, r["plays"] as? Int)
        XCTAssertEqual("Radiohead", r["name"] as? String)
        XCTAssertNil(ListenerCompare.fromStats("X", 5, nil))
        XCTAssertNil(ListenerCompare.fromStats("X", 5, ["listeners": [Any]()]))
    }

    // ------------------------------------------------------------ a whole comparison, network stubbed

    func testRunComparesAndCachesWithoutUserNames() throws {
        var asked: [URLRequest] = []
        Net.transport = { r in
            asked.append(r)
            let u = r.url!.absoluteString
            if u.contains("metadata/lookup") {
                return Net.Response(status: 200, body: Data("{\"artist_credit_name\":\"Radiohead\",\"artist_mbids\":[\"m1\"]}".utf8))
            }
            if u.contains("musicbrainz.org") { return Net.Response(status: 200, body: Data("{\"artists\":[]}".utf8)) }
            if u.contains("stats/artist/m1/listeners?range=this_year") {
                return Net.Response(status: 200, body: Data(("{\"payload\":{\"total_user_count\":16610,\"total_listen_count\":626007,"
                    + "\"listeners\":[{\"user_name\":\"a\",\"listen_count\":8347},{\"user_name\":\"b\",\"listen_count\":6001}]}}").utf8))
            }
            return Net.Response(status: 404, body: Data())
        }
        let c = ListenerCompare(dir)
        let artists: [Any] = [
            ["name": "Radiohead", "plays": 7000, "title": "Creep"],
            ["name": "Nobody Knows", "plays": 3, "title": "x"],
            ["name": "", "plays": 9],
        ]
        let out = c.run(2026, 2026, artists, lbToken: "tok")
        XCTAssertEqual(2026, out["year"] as? Int)
        XCTAssertEqual("this_year", out["range"] as? String)
        let rows = out["artists"] as? [[String: Any]] ?? []
        XCTAssertEqual(1, rows.count)
        XCTAssertEqual(2, rows.first?["rank"] as? Int)
        XCTAssertEqual(["Nobody Knows"], out["missing"] as? [String])
        let lookup = try XCTUnwrap(asked.first { $0.url!.absoluteString.contains("metadata/lookup") })
        XCTAssertEqual("Token tok", lookup.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(lookup.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("MP3Player") ?? false)
        let saved = try String(contentsOf: dir.appendingPathComponent("compare.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("user_name"))

        // a second look within a day asks nobody
        let n = asked.count
        let again = c.run(2026, 2026, artists, lbToken: "tok")
        XCTAssertEqual(n, asked.count)
        XCTAssertEqual(1, (again["artists"] as? [Any])?.count)
        XCTAssertEqual(["Nobody Knows"], again["missing"] as? [String])
    }

    func testRunReportsOldYearsOfflineAndErrors() {
        let c = ListenerCompare(dir)
        let artists: [Any] = [["name": "Radiohead", "plays": 10]]
        XCTAssertNotNil(c.run(2020, 2026, artists)["error"] as? String)
        Net.offline = true
        let off = c.run(2026, 2026, artists)
        XCTAssertEqual(true, off["offline"] as? Bool)
        XCTAssertEqual(2026, off["year"] as? Int)
        Net.offline = false
        Net.transport = { _ in Net.Response(status: 500, body: Data()) }
        XCTAssertEqual("Could not reach ListenBrainz", c.run(2025, 2026, artists)["error"] as? String)
    }
}
