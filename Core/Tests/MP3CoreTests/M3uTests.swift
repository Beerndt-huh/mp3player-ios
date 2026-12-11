// Port of M3uTest.java.
import XCTest
@testable import MP3Core

final class M3uTests: XCTestCase {

    private static func t(_ id: String, _ artist: String, _ title: String) -> Library.Track {
        var t = Library.Track(URL(fileURLWithPath: id))
        t.artist = artist
        t.title = title
        return t
    }

    private let lib: [Library.Track] = [
        t("01 Northern Lights.mp3", "Aurora Fields", "Northern Lights"),
        t("pulse.mp3", "Neon Hearts", "Pulse"),
        t("schnee.mp3", "Grauton", "Schnee über Köln"),
        t("intro-a.mp3", "A", "Intro"),
        t("intro-b.mp3", "B", "Intro"),
    ]

    func testParsesExtendedAndPlainLists() {
        let l = M3u.parse("\u{FEFF}#EXTM3U\r\n#EXTINF:215,Neon Hearts - Pulse\r\nMusic\\Neon\\pulse.mp3\r\n"
            + "# a comment\r\n\r\nhttp://radio.example/stream\r\n/sdcard/Music/x.mp3\r\n")
        XCTAssertEqual(2, l.count)
        XCTAssertEqual("pulse.mp3", l[0].fileName())
        XCTAssertEqual("Neon Hearts - Pulse", l[0].title)
        XCTAssertEqual(215, l[0].seconds)
        XCTAssertEqual("x.mp3", l[1].fileName())
        XCTAssertEqual("", l[1].title)
        XCTAssertEqual("a b.mp3", M3u.parse("file:///storage/a%20b.mp3")[0].fileName(), "a%20b.mp3 is decoded")
    }

    func testMatchesByNameThenArtistTitleThenTitle() {
        let m = M3u.match(M3u.parse("#EXTM3U\n"
            + "D:\\Music\\01 NORTHERN LIGHTS.MP3\n"                 // file name, any case
            + "#EXTINF:-1,Grauton - Schnee uber Koln\nother/name.mp3\n"   // #EXTINF, without accents
            + "Neon Hearts - Pulse.flac\n"                           // "Artist - Title" file name
            + "07 Pulse.mp3\n"                                       // the same song again: once only
            + "Intro.mp3\n"                                          // two songs called Intro: not guessed
            + "missing.mp3\n"), lib, nil)
        XCTAssertEqual(["01 Northern Lights.mp3", "schnee.mp3", "pulse.mp3"], m.ids)
        XCTAssertEqual(2, m.missing)
    }

    func testRenamedImportsAreFound() {
        let m = M3u.match(M3u.parse("Pulse.mp3\n"), lib, ["Pulse.mp3": "pulse.mp3"])
        XCTAssertEqual(["pulse.mp3"], m.ids)
    }

    func testWritesAnExtendedList() {
        var a = M3uTests.t("pulse.mp3", "Neon Hearts", "Pulse")
        a.ms = 214600
        let b = M3uTests.t("memo.mp3", "", "")
        XCTAssertEqual("#EXTM3U\n#EXTINF:215,Neon Hearts - Pulse\npulse.mp3\n#EXTINF:-1,memo\nmemo.mp3\n",
                       M3u.write([a, b]))
        XCTAssertEqual(["pulse.mp3", "memo.mp3"], M3u.match(M3u.parse(M3u.write([a, b])), [a, b], nil).ids,
                       "round trip")
        XCTAssertEqual("Road trip", Library.playlistName("Road trip.M3U8"))
        XCTAssertEqual("Imported playlist", Library.playlistName(".m3u"))
    }
}
