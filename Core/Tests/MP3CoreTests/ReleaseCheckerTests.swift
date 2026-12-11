// Port of the ArtistStats and ReleaseChecker parts of MiscTest.java (artist splitting, release diffing), plus tests
// for the stored artist stats and a whole release check against a stubbed Deezer.
import XCTest
@testable import MP3Core

final class ReleaseCheckerTests: XCTestCase {

    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("releases-\(UUID().uuidString)")
    }

    override func tearDown() {
        Net.transport = nil
        Net.offline = false
        try? FileManager.default.removeItem(at: dir)
    }

    func testSplitArtists() {
        XCTAssertEqual(["A", "B"], ArtistStats.split("A feat. B"))
        XCTAssertEqual(["A", "B"], ArtistStats.split("A ft B"))
        XCTAssertEqual(["A", "B"], ArtistStats.split("A Featuring B"))
        XCTAssertEqual(["A", "B", "C"], ArtistStats.split("A; B / C"))
        XCTAssertEqual(["AC/DC"], ArtistStats.split("AC/DC"))       // no spaces: one name
        XCTAssertEqual(["Daft Punk"], ArtistStats.split("  Daft Punk "))
        XCTAssertTrue(ArtistStats.split("").isEmpty)
        XCTAssertTrue(ArtistStats.split(nil).isEmpty)
    }

    private static let DAY = 24 * 3600 * 1000

    private func day(_ ms: Int) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        let d = c.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ms) / 1000))
        return String(format: "%04ld-%02ld-%02ld", d.year!, d.month!, d.day!)
    }

    private func album(_ id: Int, _ releasedMs: Int) -> [String: Any] {
        ["id": id, "title": "R\(id)", "release_date": day(releasedMs)]
    }

    private func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    func testFirstLookOnlyRemembersTheCatalogue() {
        let now = now()
        let albums: [Any] = [album(1, now), album(2, now - 400 * Self.DAY)]
        var seen = Set<Int>()
        XCTAssertTrue(ReleaseChecker.newReleases(albums, &seen, true, now).isEmpty)
        XCTAssertEqual([1, 2], seen)
    }

    func testOnlyUnseenRecentReleasesAreAnnounced() {
        let now = now()
        let albums: [Any] = [
            album(1, now - 2 * Self.DAY),      // seen before
            album(2, now - 3 * Self.DAY),      // new
            album(3, now - 300 * Self.DAY),    // new to us but old catalogue
            ["id": 4, "title": "No date"] as [String: Any],
        ]
        var seen: Set<Int> = [1]
        let out = ReleaseChecker.newReleases(albums, &seen, false, now)
        XCTAssertEqual(2, out.count)
        XCTAssertEqual(2, out[0]["id"] as? Int)
        XCTAssertEqual(4, out[1]["id"] as? Int)
        XCTAssertEqual([1, 2, 3, 4], seen)
    }

    func testAnnouncementsAreCappedPerArtist() {
        let now = now()
        let albums: [Any] = (1...6).map { album($0, now - Self.DAY) }
        var seen: Set<Int> = [99]
        XCTAssertEqual(ReleaseChecker.MAX_NOTIFICATIONS_PER_ARTIST, ReleaseChecker.newReleases(albums, &seen, false, now).count)
        XCTAssertEqual(7, seen.count)      // all remembered, so the rest never alert later
    }

    func testReleaseDatesParseLikeSimpleDateFormat() {
        XCTAssertNotNil(ReleaseChecker.releaseTime("2026-11-05"))
        XCTAssertEqual(ReleaseChecker.releaseTime("2026-11-05"), ReleaseChecker.releaseTime("2026-11-05T00:00"))
        XCTAssertNil(ReleaseChecker.releaseTime(""))
        XCTAssertNil(ReleaseChecker.releaseTime("soon"))
        // Deezer's "unknown" date is lenient-parsed to a day long ago, so it never alerts as new
        let unknown = try? XCTUnwrap(ReleaseChecker.releaseTime("0000-00-00"))
        XCTAssertLessThan(unknown ?? 0, now() - ReleaseChecker.RECENT_MS)
    }

    // ------------------------------------------------------------ ArtistStats storage

    private func object(_ s: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]) ?? [:]
    }

    private func followed() -> String {
        let prefs = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("releases.json")))) as? [String: Any]
        return prefs?["artists"] as? String ?? "[]"
    }

    func testThreePlaysFollowAnArtistUnlessTheUserDecided() {
        let s = ArtistStats(dir)
        XCTAssertFalse(s.countPlay(["Nova", " Lumen Drive "]))
        XCTAssertFalse(s.countPlay(["nova"]))
        XCTAssertEqual("[]", followed())
        XCTAssertTrue(s.countPlay(["NOVA"]))                 // third play: followed, the checker hears of it
        XCTAssertEqual("[\"Nova\"]", followed())
        let a = object(s.json())
        let nova = a["nova"] as? [String: Any] ?? [:]
        XCTAssertEqual("Nova", nova["name"] as? String)
        XCTAssertEqual(3, nova["plays"] as? Int)
        XCTAssertEqual(true, nova["follow"] as? Bool)
        XCTAssertEqual("Lumen Drive", (a["lumen drive"] as? [String: Any])?["name"] as? String)

        XCTAssertTrue(s.setFollow("nova", false))
        XCTAssertFalse(s.countPlay(["Nova"]))                // decided: stays unfollowed
        XCTAssertEqual("[]", followed())
        XCTAssertFalse(s.setFollow("nobody", true))
        XCTAssertTrue(s.add("  Zed "))
        XCTAssertTrue(s.add("Abba"))
        XCTAssertEqual("[\"Abba\",\"Zed\"]", followed())
        XCTAssertEqual(0, (object(s.json())["zed"] as? [String: Any])?["plays"] as? Int)
        XCTAssertFalse(s.add("  "))
        XCTAssertTrue(s.remove("zed"))
        XCTAssertNil(object(s.json())["zed"])
        XCTAssertEqual("[\"Abba\"]", followed())
    }

    func testTrackPlaysAreCountedAndForgotten() {
        let s = ArtistStats(dir)
        s.countTrack("a.mp3")
        s.countTrack("a.mp3")
        s.countTrack("b.mp3")
        s.countTrack("")
        XCTAssertEqual(["a.mp3": 2, "b.mp3": 1], s.trackPlays())
        XCTAssertEqual(2, object(s.tracksJson())["a.mp3"] as? Int)
        s.forgetTrack("a.mp3")
        XCTAssertEqual(0, s.plays("a.mp3"))
        XCTAssertEqual(1, s.plays("b.mp3"))
    }

    // ------------------------------------------------------------ a whole check against a stubbed Deezer

    private func stubDeezer(albums: @escaping () -> [Any], found: Bool = true) -> () -> [String] {
        var asked: [String] = []
        Net.transport = { r in
            let u = r.url!.absoluteString
            asked.append(u)
            XCTAssertEqual("application/json", r.value(forHTTPHeaderField: "Accept"))
            var o: [String: Any] = [:]
            if u.contains("search/artist") {
                o = ["data": found ? [["id": 7, "name": "nova"], ["id": 8, "name": "Nova Twins"]] : [["id": 8, "name": "Nova Twins"]]]
            } else if u.contains("artist/7/albums") {
                o = ["data": albums()]
            } else {
                return Net.Response(status: 500, body: Data())
            }
            return Net.Response(status: 200, body: try JSONSerialization.data(withJSONObject: o))
        }
        return { asked }
    }

    func testCheckRemembersTheCatalogueThenAnnouncesNewReleases() {
        let stats = ArtistStats(dir), checker = ReleaseChecker(dir)
        XCTAssertEqual("{}", checker.last())
        stats.add("Nova")
        let now = now()
        var catalogue: [Any] = [album(1, now - 400 * Self.DAY)]
        let asked = stubDeezer(albums: { catalogue })
        var posted: [ReleaseChecker.Release] = []

        let first = object(checker.run(canNotify: true, notify: { posted.append($0) }))
        XCTAssertEqual(0, first["posted"] as? Int)
        XCTAssertEqual(1, first["checked"] as? Int)
        XCTAssertEqual(0, first["failed"] as? Int)
        XCTAssertTrue(posted.isEmpty)
        XCTAssertEqual("{\"nova\":\"found\"}", checker.lookupState())
        XCTAssertEqual(2, asked().count)                            // search, albums

        var fresh = album(2, now - Self.DAY)
        fresh["link"] = "https://www.deezer.com/album/2"
        catalogue.append(fresh)
        // without permission the new release stays unseen …
        XCTAssertEqual(0, object(checker.run(canNotify: false, notify: { posted.append($0) }))["posted"] as? Int)
        XCTAssertTrue(posted.isEmpty)
        XCTAssertEqual(3, asked().count)                            // the id is kept: albums only
        // … and alerts once it is allowed, only once
        XCTAssertEqual(1, object(checker.run(canNotify: true, notify: { posted.append($0) }))["posted"] as? Int)
        XCTAssertEqual(0, object(checker.run(canNotify: true, notify: { posted.append($0) }))["posted"] as? Int)
        XCTAssertEqual(1, posted.count)
        XCTAssertEqual("Nova", posted[0].artist)
        XCTAssertEqual("R2", posted[0].title)
        XCTAssertEqual(2, posted[0].albumId)
        XCTAssertEqual("https://www.deezer.com/album/2", posted[0].link)
        XCTAssertEqual(1, object(checker.last())["checked"] as? Int)
    }

    func testUnknownArtistIsMarkedMissingAndFailuresAreCounted() {
        let stats = ArtistStats(dir), checker = ReleaseChecker(dir)
        stats.add("Nova")
        _ = stubDeezer(albums: { [] }, found: false)
        let r = object(checker.run(canNotify: true, notify: { _ in XCTFail() }))
        XCTAssertEqual(0, r["failed"] as? Int)
        XCTAssertEqual("{\"nova\":\"missing\"}", checker.lookupState())

        Net.transport = { _ in Net.Response(status: 503, body: Data()) }
        XCTAssertEqual(1, object(checker.run(canNotify: true, notify: { _ in }))["failed"] as? Int)

        Net.offline = true
        let off = object(checker.run(canNotify: true, notify: { _ in }))
        XCTAssertEqual(true, off["offline"] as? Bool)
        XCTAssertEqual(1, object(checker.last())["failed"] as? Int)    // an offline run is not recorded
    }

    func testStopEndsTheCheckEarly() {
        let stats = ArtistStats(dir), checker = ReleaseChecker(dir)
        stats.add("Nova")
        stats.add("Abba")
        _ = stubDeezer(albums: { [] })
        let r = object(checker.run(canNotify: true, notify: { _ in }, stop: { true }))
        XCTAssertEqual(0, r["checked"] as? Int)
    }
}
