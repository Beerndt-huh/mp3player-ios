// Port of the SongMatcher tests in DownloadLogicTest.java (guessing artist / title, ranking Deezer hits) and
// PlaylistParseTest.java (playlist entries, album search results).
import XCTest
@testable import MP3Core

final class SongMatcherTests: XCTestCase {

    /// JSONObject.getLong / getInt.
    private func long(_ v: Any?) -> Int? {
        (v as? Int) ?? (v as? NSNumber)?.intValue
    }

    /// new JSONObject(text).
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // ------------------------------------------------------------ guessing artist / title (DownloadLogicTest)

    func testCleanTitleDropsDecorationsButKeepsVersions() {
        XCTAssertEqual("Song", SongMatcher.cleanTitle("Song (Official Video)"))
        XCTAssertEqual("Song", SongMatcher.cleanTitle("Song [Official Music Video] (HD)"))
        XCTAssertEqual("Song", SongMatcher.cleanTitle("Song (Lyrics)"))
        XCTAssertEqual("Song", SongMatcher.cleanTitle("Song (Remastered 2011)"))
        XCTAssertEqual("Song (feat. B)", SongMatcher.cleanTitle("Song (feat. B) [Official Audio]"))
        XCTAssertEqual("Song (Live)", SongMatcher.cleanTitle("Song (Live)"))
        XCTAssertEqual("Song (Remix)", SongMatcher.cleanTitle("\"Song (Remix)\""))
    }

    func testGuessFromVideoTitle() {
        XCTAssertEqual(["Daft Punk", "Get Lucky ft. Pharrell Williams, Nile Rodgers"],
                       SongMatcher.guess("Daft Punk - Get Lucky (Official Audio) ft. Pharrell Williams, Nile Rodgers",
                                         "Daft Punk", nil, nil))
        XCTAssertEqual(["Artist", "Title"], SongMatcher.guess("Artist – Title [Official Video]", "Some Channel", nil, nil))
        XCTAssertEqual(["Artist", "Title"], SongMatcher.guess("Artist | Title", "", nil, nil))
    }

    func testGuessArtistColonTitleOnlyWhenItIsTheChannel() {
        XCTAssertEqual(["Kevin MacLeod", "Monkeys Spinning Monkeys"],
                       SongMatcher.guess("Kevin MacLeod: Monkeys Spinning Monkeys", "Kevin MacLeod Archive", nil, nil))
        // a colon inside a title is left alone
        XCTAssertEqual(["Neon Hearts", "Part 2: The Return"],
                       SongMatcher.guess("Part 2: The Return", "Neon Hearts", nil, nil))
    }

    func testGuessSwapsTitleDashArtist() {
        XCTAssertEqual(["Lumen Drive", "Glass Harbour (Live at the Pier)"],
                       SongMatcher.guess("Glass Harbour (Live at the Pier) – Lumen Drive", "Lumen Drive", nil, nil))
    }

    func testGuessUsesMusicFieldsWhenPresent() {
        // YouTube Music / "Topic" uploads carry artist and track; the first listed artist is the main one
        XCTAssertEqual(["Neon Hearts", "Pulse"],
                       SongMatcher.guess("Pulse", "Neon Hearts - Topic", "Neon Hearts, Grauton", "Pulse"))
    }

    func testGuessFallsBackToChannelName() {
        XCTAssertEqual(["Neon Hearts", "Pulse"], SongMatcher.guess("Pulse (Official Video)", "Neon Hearts VEVO", nil, nil))
        XCTAssertEqual(["Kira Sol", "Pulse"], SongMatcher.guess("Pulse", "Kira Sol - Topic", "NA", "null"))
    }

    func testNormaliseNames() {
        XCTAssertEqual("beyonce", SongMatcher.norm("Beyoncé"))
        XCTAssertEqual("simon and garfunkel", SongMatcher.norm("Simon & Garfunkel"))
        XCTAssertEqual("beatles", SongMatcher.norm("The Beatles"))
        XCTAssertEqual("song", SongMatcher.norm("Song (Remastered)"))
    }

    // ------------------------------------------------------------ ranking Deezer hits (DownloadLogicTest)

    private static func hit(_ id: Int, _ title: String, _ artist: String, _ album: String, _ albumId: Int,
                            _ dur: Int) -> [String: Any] {
        ["id": id, "title": title, "title_short": title, "duration": dur,
         "artist": ["name": artist],
         "album": ["id": albumId, "title": album,
                   "cover_xl": "https://cdn/x/\(albumId)", "cover_medium": "https://cdn/m/\(albumId)"]]
    }

    func testRankPrefersRightArtistTitleAndLength() throws {
        let hits: [Any] = [
            Self.hit(1, "Pulse", "Some Cover Band", "Covers Vol. 3", 10, 200),
            Self.hit(2, "Pulse (Live)", "Neon Hearts", "Live 2020", 20, 260),
            Self.hit(3, "Pulse", "Neon Hearts", "Afterglow", 30, 201),
            Self.hit(4, "Totally Different", "Other", "X", 40, 200),
        ]
        let r = SongMatcher.rank(hits, "Neon Hearts", "Pulse", 200, 5)
        XCTAssertEqual(3, long(r[0]["deezerId"]))
        XCTAssertEqual("Afterglow", r[0]["album"] as? String)
        XCTAssertEqual("https://cdn/x/30", r[0]["cover"] as? String)
        XCTAssertTrue(try XCTUnwrap(r[0]["score"] as? Double) > XCTUnwrap(r[1]["score"] as? Double))
        for c in r { XCTAssertTrue(long(c["deezerId"]) != 4, "weak match kept: \(c)") }
    }

    func testOtherSongsOfTheSameArtistAreNoCandidates() {
        let hits: [Any] = [
            Self.hit(1, "Monkeys Spinning Monkeys", "Kevin MacLeod", "Monkeys Spinning Monkeys", 1, 125),
            Self.hit(2, "Sneaky Snitch", "Kevin MacLeod", "Sneaky Snitch", 2, 136),
        ]
        let r = SongMatcher.rank(hits, "Kevin MacLeod", "Monkeys Spinning Monkeys", 130, 5)
        XCTAssertEqual(1, r.count)
        XCTAssertEqual(1, long(r[0]["deezerId"]))
    }

    func testRankDropsDuplicatesAndLimits() {
        let hits: [Any] = [
            Self.hit(1, "Pulse", "Neon Hearts", "Afterglow", 30, 200),
            Self.hit(2, "Pulse", "Neon Hearts", "Afterglow", 30, 200),
            Self.hit(3, "Pulse", "Neon Hearts", "Best Of", 31, 200),
            Self.hit(4, "Pulse", "Neon Hearts", "Singles", 32, 200),
        ]
        XCTAssertEqual(2, SongMatcher.rank(hits, "Neon Hearts", "Pulse", 200, 2).count)
        XCTAssertEqual(3, SongMatcher.rank(hits, "Neon Hearts", "Pulse", 200, 9).count)
    }

    // ------------------------------------------------------------ playlists and albums (PlaylistParseTest)

    func testPlaylistEntriesSkipPrivateVideosAndBuildWatchLinks() throws {
        let o = try object("{\"title\":\"Road Trip\",\"entries\":["
            + "{\"id\":\"abc\",\"title\":\"Neon Hearts - Pulse\",\"channel\":\"Neon Hearts\",\"duration\":201,"
            + "\"thumbnails\":[{\"url\":\"https://i/1.jpg\"},{\"url\":\"https://i/2.jpg\"}]},"
            + "{\"id\":\"def\",\"title\":\"[Private video]\"},"
            + "{\"url\":\"https://www.youtube.com/watch?v=ghi\",\"title\":\"Kira Sol - Hymn\",\"uploader\":\"Kira\",\"channel\":null},"
            + "{\"title\":\"no id\"}]}")
        let r = SongMatcher.playlistFrom(o, "https://youtube.com/playlist?list=x")
        XCTAssertEqual("Road Trip", r["title"] as? String)
        XCTAssertEqual(2, long(r["count"]))
        XCTAssertEqual(2, long(r["skipped"]))
        let items = try XCTUnwrap(r["items"] as? [[String: Any]])
        XCTAssertEqual("https://www.youtube.com/watch?v=abc", items[0]["url"] as? String)
        XCTAssertEqual("https://i/2.jpg", items[0]["thumb"] as? String)
        XCTAssertEqual("Kira", items[1]["channel"] as? String)
        XCTAssertEqual("https://www.youtube.com/watch?v=ghi", items[1]["url"] as? String)
    }

    func testAlbumSearchResultsKeepCoversAndSkipUnusableEntries() throws {
        let o = try object("{\"data\":["
            + "{\"title\":\"Night Ferries\",\"cover_xl\":\"https://c/1000.jpg\",\"cover_medium\":\"https://c/250.jpg\",\"nb_tracks\":11,\"artist\":{\"name\":\"Lumen Drive\"}},"
            + "{\"title\":\"No art\",\"cover_xl\":\"\"},"
            + "{\"title\":\"\",\"cover_xl\":\"https://c/x.jpg\"},"
            + "{\"title\":\"Big only\",\"cover_big\":\"https://c/500.jpg\"},"
            + "{\"title\":\"Third\",\"cover_xl\":\"https://c/3.jpg\"}]}")
        let r = SongMatcher.albumsFrom(o, 3)
        XCTAssertEqual(3, r.count)
        XCTAssertEqual("Night Ferries", r[0]["album"] as? String)
        XCTAssertEqual("Lumen Drive", r[0]["artist"] as? String)
        XCTAssertEqual("https://c/1000.jpg", r[0]["cover"] as? String)
        XCTAssertEqual("https://c/250.jpg", r[0]["coverSmall"] as? String)
        XCTAssertEqual(11, long(r[0]["tracks"]))
        XCTAssertEqual("https://c/500.jpg", r[1]["cover"] as? String)
        XCTAssertEqual("https://c/500.jpg", r[1]["coverSmall"] as? String)
        XCTAssertEqual("", r[1]["artist"] as? String)
        XCTAssertEqual("Third", r[2]["album"] as? String)
        XCTAssertEqual(1, SongMatcher.albumsFrom(o, 1).count)
    }
}
