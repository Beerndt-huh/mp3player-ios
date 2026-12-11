// Port of LyricsFinderTest.java, plus `find` with the network stubbed.
import XCTest
@testable import MP3Core
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class LyricsFinderTests: XCTestCase {

    override func tearDown() {
        Net.transport = nil
        Net.offline = false
    }

    private func hit(_ id: Int, _ track: String, _ artist: String, _ dur: Double, _ synced: String?, _ plain: String?) -> [String: Any] {
        ["id": id, "trackName": track, "artistName": artist, "duration": dur, "instrumental": false,
         "syncedLyrics": synced ?? NSNull(), "plainLyrics": plain ?? NSNull()]
    }

    private func id(_ o: [String: Any]?) -> Int? {
        (o?["id"] as? NSNumber)?.intValue ?? o?["id"] as? Int
    }

    func testSyncedLyricsArePreferredAndNullsAreEmpty() {
        let r = LyricsFinder.result(hit(1, "Pulse", "Neon Hearts", 200, "[00:01.00]Hi", "Hi"))
        XCTAssertEqual(true, r?["synced"] as? Bool)
        XCTAssertEqual("[00:01.00]Hi", r?["text"] as? String)
        XCTAssertEqual(false, LyricsFinder.result(hit(1, "Pulse", "Neon Hearts", 200, nil, "Hi"))?["synced"] as? Bool)
        XCTAssertNil(LyricsFinder.result(hit(1, "Pulse", "Neon Hearts", 200, nil, nil)), "no lyrics at all")
        XCTAssertEqual(true, LyricsFinder.result(["instrumental": true])?["instrumental"] as? Bool)
    }

    func testSearchHitsMustFitTheSong() {
        let hits: [Any] = [
            hit(1, "Pulse (Live)", "Neon Hearts", 260, "[00:01.00]live", nil),       // other length: out
            hit(2, "Pulse", "Someone Else", 200, "[00:01.00]cover", nil),            // other artist: too weak
            hit(3, "Pulse", "Neon Hearts", 201, nil, "plain"),
            hit(4, "Pulse", "Neon Hearts", 203, "[00:01.00]synced", nil),
        ]
        // same title + artist; 4 is synced (+0.5) but 2 s further off in length (-1)
        XCTAssertEqual(3, id(LyricsFinder.pick(hits, "Neon Hearts feat. Grauton", "Pulse", 200)))
        XCTAssertEqual(4, id(LyricsFinder.pick(hits, "Neon Hearts", "Pulse", 0)), "length unknown: the synced one")
        XCTAssertNil(LyricsFinder.pick(hits, "Kira Sol", "Summer Static", 200), "nothing fits")
        XCTAssertEqual(-Double.infinity, LyricsFinder.score(hits[0] as! [String: Any], "Neon Hearts", "Pulse", 200))
    }

    func testExactLookupFirstThenACheckedSearch() throws {
        var urls: [String] = []
        Net.transport = { r in
            let u = r.url!.absoluteString
            urls.append(u)
            if u.contains("/get?") { return Net.Response(status: 404, body: Data("{\"code\":404}".utf8)) }
            let body = "[{\"id\":7,\"trackName\":\"Pulse\",\"artistName\":\"Neon Hearts\",\"duration\":200.4,"
                + "\"instrumental\":false,\"syncedLyrics\":\"[00:01.00]Hi\",\"plainLyrics\":\"Hi\"}]"
            return Net.Response(status: 200, body: Data(body.utf8))
        }
        let r = try LyricsFinder.find("Neon Hearts feat. Grauton", "Pulse", "Afterglow (Deluxe)", 200)
        XCTAssertEqual(true, r?["synced"] as? Bool)
        XCTAssertEqual("[00:01.00]Hi", r?["text"] as? String)
        XCTAssertEqual(LyricsFinder.API + "get?artist_name=Neon+Hearts&track_name=Pulse&album_name=Afterglow+%28Deluxe%29&duration=200", urls[0])
        XCTAssertEqual(LyricsFinder.API + "search?track_name=Pulse&artist_name=Neon+Hearts", urls[1])

        Net.transport = { r in
            r.url!.absoluteString.contains("/get?")
                ? Net.Response(status: 200, body: Data("{\"instrumental\":true,\"syncedLyrics\":null,\"plainLyrics\":null}".utf8))
                : Net.Response(status: 500, body: Data())
        }
        XCTAssertEqual(true, try LyricsFinder.find("Neon Hearts", "Pulse", "", 0)?["instrumental"] as? Bool)
        Net.transport = { _ in Net.Response(status: 503, body: Data()) }
        XCTAssertThrowsError(try LyricsFinder.find("Neon Hearts", "Pulse", "", 0))
    }
}
