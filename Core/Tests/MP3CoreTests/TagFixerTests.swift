// Port of TagFixerTest.java, plus fillMissing and apply on real files with Deezer stubbed.
import XCTest
@testable import MP3Core
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class TagFixerTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TagFixerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        Net.transport = nil
        Net.offline = false
        TagFixer.squareJpeg = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func track(_ id: String, _ title: String, _ artist: String, _ album: String, _ trackNo: Int, _ cover: Bool) -> Library.Track {
        var t = Library.Track(URL(fileURLWithPath: "/nonexistent/" + id))
        t.title = title
        t.artist = artist
        t.album = album
        t.trackNo = trackNo
        t.hasCover = cover
        return t
    }

    private func match() -> [String: Any] {
        ["title": "Pulse (Remastered)", "artist": "Neon Hearts", "album": "Afterglow", "albumArtist": "Neon Hearts",
         "track": 4, "disc": 1, "cover": "https://cdn/x.jpg", "score": 7.5]
    }

    func testOnlyEmptyFieldsAreFilled() {
        let c = TagFixer.missingFields(track("a.mp3", "Pulse", "Neon Hearts", "", 0, false), match())
        XCTAssertEqual("Afterglow", c["album"] as? String)
        XCTAssertEqual("Neon Hearts", c["albumArtist"] as? String)
        XCTAssertEqual(4, c["track"] as? Int)
        XCTAssertEqual(1, c["disc"] as? Int)
        XCTAssertEqual("https://cdn/x.jpg", c["cover"] as? String)
        XCTAssertNil(c["title"], "own title stays")
        XCTAssertNil(c["artist"], "own artist stays")
    }

    func testNumbersAndCoverOnlyComeWithTheSameAlbum() {
        // the song is on a compilation; the match is the original album: its track number and cover do not fit
        let c = TagFixer.missingFields(track("a.mp3", "Pulse", "Neon Hearts", "Road Trip Mix", 0, false), match())
        XCTAssertEqual(0, c.count)
        // same album, written a little differently ("Deluxe"): fits
        let d = TagFixer.missingFields(track("a.mp3", "Pulse", "Neon Hearts", "afterglow (deluxe)", 0, false), match())
        XCTAssertEqual(4, d["track"] as? Int)
        XCTAssertNil(d["album"], "album tag kept")
        // a song that already has a cover and a number keeps them
        let e = TagFixer.missingFields(track("a.mp3", "Pulse", "Neon Hearts", "Afterglow", 2, true), match())
        XCTAssertNil(e["cover"])
        XCTAssertNil(e["track"])
        XCTAssertEqual(1, e["disc"] as? Int)
    }

    func testUntaggedSongsGetEverything() {
        let c = TagFixer.missingFields(track("x.mp3", "", "", "", 0, false), match())
        XCTAssertEqual("Pulse (Remastered)", c["title"] as? String)
        XCTAssertEqual("Neon Hearts", c["artist"] as? String)
        XCTAssertEqual("Afterglow", c["album"] as? String)
    }

    func testUntaggedSongsAreSearchedByTheirFileName() {
        XCTAssertEqual(["Neon Hearts", "Pulse"],
                       TagFixer.query(track("03 - Neon Hearts - Pulse (Official Video).mp3", "", "", "", 0, false)))
        XCTAssertEqual(["Kira Sol", "Summer Static"], TagFixer.query(track("whatever.mp3", "Summer Static", "Kira Sol", "", 0, false)))
        // an artist tag but no title: the title comes from the file name
        XCTAssertEqual(["Grauton", "fahrt ins blaue"], TagFixer.query(track("fahrt_ins_blaue.mp3", "", "Grauton", "", 0, false)))
    }

    // ------------------------------------------------------------ with files and a stubbed Deezer

    private static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9]

    /// Deezer: one confident hit for "Neon Hearts - Pulse", nothing for anything else; the cover as bytes.
    private func stubDeezer() {
        Net.transport = { r in
            let u = r.url!.absoluteString
            func ok(_ s: String) -> Net.Response { Net.Response(status: 200, body: Data(s.utf8)) }
            if u.hasPrefix("https://cdn.example/") { return Net.Response(status: 200, body: Data(TagFixerTests.jpeg)) }
            if u.contains("/search?") {
                if !u.contains("Pulse") { return ok("{\"data\":[]}") }
                return ok("{\"data\":[{\"id\":11,\"title\":\"Pulse\",\"title_short\":\"Pulse\",\"duration\":0,"
                          + "\"artist\":{\"name\":\"Neon Hearts\"},\"album\":{\"id\":22,\"title\":\"Afterglow\","
                          + "\"cover_xl\":\"https://cdn.example/xl.jpg\",\"cover_medium\":\"https://cdn.example/m.jpg\"}}]}")
            }
            if u.contains("/track/11") { return ok("{\"track_position\":4,\"disk_number\":1,\"release_date\":\"2021-05-01\"}") }
            if u.contains("/album/22") { return ok("{\"artist\":{\"name\":\"Neon Hearts\"}}") }
            return Net.Response(status: 404, body: Data())
        }
    }

    private func library() throws -> Library {
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: lib.musicDir(), withIntermediateDirectories: true)
        try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Pulse").text("TPE1", TagBuilder.LATIN1, "Neon Hearts")
            .write(lib.musicDir().appendingPathComponent("pulse.mp3"), nil)
        try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Unknown Thing").text("TPE1", TagBuilder.LATIN1, "Nobody")
            .write(lib.musicDir().appendingPathComponent("other.mp3"), nil)
        lib.scan()
        return lib
    }

    func testLookupGivesTheMatchesOfOneSong() throws {
        stubDeezer()
        let lib = try library()
        let r = TagFixer.lookup(try XCTUnwrap(lib.find("pulse.mp3")))
        XCTAssertEqual("pulse.mp3", r["id"] as? String)
        XCTAssertEqual("Neon Hearts", (r["query"] as? [String: Any])?["artist"] as? String)
        let m = try XCTUnwrap((r["matches"] as? [[String: Any]])?.first)
        XCTAssertEqual("Afterglow", m["album"] as? String)
        XCTAssertEqual(4, (m["track"] as? NSNumber)?.intValue ?? m["track"] as? Int)
        XCTAssertEqual("https://cdn.example/xl.jpg", m["cover"] as? String)
    }

    func testFillMissingWritesTheCoverAndTheEmptyFields() throws {
        stubDeezer()
        let lib = try library()
        var progress: [String] = []
        TagFixer.squareJpeg = { img, size in
            XCTAssertEqual(TagFixer.COVER_SIZE, size)
            return img
        }
        let r = TagFixer.fillMissing(lib, ["pulse.mp3", "gone.mp3", "other.mp3"], { done, total, name in
            progress.append("\(done)/\(total) \(name)")
        }, { false }, pauseMs: 0)
        XCTAssertEqual(["1/3 Pulse", "3/3 Unknown Thing"], progress)
        XCTAssertEqual(2, r["checked"] as? Int)
        XCTAssertEqual(1, r["fixed"] as? Int)
        XCTAssertEqual(1, r["covers"] as? Int)
        XCTAssertEqual(1, r["notFound"] as? Int)
        XCTAssertEqual(0, r["failed"] as? Int)
        XCTAssertEqual(false, r["cancelled"] as? Bool)
        let t = try XCTUnwrap(lib.find("pulse.mp3"))
        XCTAssertEqual("Afterglow", t.album)
        XCTAssertEqual(4, t.trackNo)
        XCTAssertEqual("Pulse", t.title, "own title stays")
        XCTAssertTrue(t.hasCover)
        XCTAssertEqual(TagFixerTests.jpeg, Id3.readCover(t.file))

        // cancelled before the first song: nothing is checked
        let c = TagFixer.fillMissing(lib, ["other.mp3"], nil, { true }, pauseMs: 0)
        XCTAssertEqual(0, c["checked"] as? Int)
        XCTAssertEqual(true, c["cancelled"] as? Bool)
    }

    func testApplyNeedsTheCoverToDownload() throws {
        stubDeezer()
        let lib = try library()
        XCTAssertEqual("Could not download the cover",
                       TagFixer.apply(lib, "other.mp3", ["album": "X", "cover": "https://elsewhere.example/404.jpg"], true))
        XCTAssertEqual("", lib.find("other.mp3")?.album, "nothing written")
        XCTAssertNil(TagFixer.fetchCover("http://cdn.example/plain-http.jpg"), "https only")
        XCTAssertNil(TagFixer.apply(lib, "other.mp3", ["album": "X", "track": 2, "cover": ""], true), "\"\" keeps the cover")
        XCTAssertEqual("X", lib.find("other.mp3")?.album)
        XCTAssertEqual(2, lib.find("other.mp3")?.trackNo)
        Net.offline = true
        XCTAssertNil(TagFixer.fetchCover("https://cdn.example/xl.jpg"))
    }
}
