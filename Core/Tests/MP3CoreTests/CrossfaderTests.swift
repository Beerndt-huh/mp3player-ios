// Port of CrossfaderTest.java, plus tests of left() and sameAlbum() (pure on iOS; part of the service on Android).
import XCTest
@testable import MP3Core

final class CrossfaderTests: XCTestCase {

    func testEqualPowerCurve() {
        let start = Crossfader.volumes(0), mid = Crossfader.volumes(0.5), end = Crossfader.volumes(1)
        XCTAssertEqual(1, start[0], accuracy: 1e-6)
        XCTAssertEqual(0, start[1], accuracy: 1e-6)
        XCTAssertEqual(0, end[0], accuracy: 1e-6)
        XCTAssertEqual(1, end[1], accuracy: 1e-6)
        // the summed power stays the same all the way through
        var p = 0.0
        while p <= 1 {
            let v = Crossfader.volumes(p)
            XCTAssertEqual(1, v[0] * v[0] + v[1] * v[1], accuracy: 1e-5)
            p += 0.1
        }
        XCTAssertEqual(mid[0], mid[1], accuracy: 1e-6)
        XCTAssertEqual(1, Crossfader.volumes(7)[1], accuracy: 1e-6, "clamped")
    }

    func testStartsWhenTheRestOfTheSongFitsTheFade() {
        let fade = 6000, dur = 200_000
        XCTAssertFalse(Crossfader.due(dur, 190_000, 1, fade))        // 10 s left
        XCTAssertTrue(Crossfader.due(dur, 194_000, 1, fade))         // 6 s left
        XCTAssertTrue(Crossfader.due(dur, 199_000, 1, fade))
        XCTAssertFalse(Crossfader.due(dur, 199_700, 1, fade), "too late to bother")
        XCTAssertTrue(Crossfader.due(dur, 188_000, 2, fade), "at double speed 12 s of song are 6 s")
        XCTAssertFalse(Crossfader.due(15_000, 10_000, 1, fade), "short songs are not faded")
        XCTAssertFalse(Crossfader.due(dur, 199_000, 1, 0), "off")
        XCTAssertFalse(Crossfader.due(Crossfader.TIME_UNSET, 0, 1, fade), "length unknown")
    }

    // ------------------------------------------------------------ iOS only

    func testRealTimeLeft() {
        XCTAssertEqual(6000, Crossfader.left(200_000, 194_000, 1))
        XCTAssertEqual(3000, Crossfader.left(200_000, 194_000, 2))
        XCTAssertEqual(6000, Crossfader.left(200_000, 194_000, 0), "no speed counts as normal speed")
    }

    private func track(_ id: String, _ album: String, _ albumArtist: String = "") -> Library.Track {
        var t = Library.Track(URL(fileURLWithPath: "/nonexistent/" + id))
        t.album = album
        t.albumArtist = albumArtist
        return t
    }

    func testSongsOfOneAlbumStayGapless() {
        let a1 = track("a1.mp3", "A"), a2 = track("a2.mp3", "A"), b = track("b.mp3", "B")
        XCTAssertTrue(Crossfader.sameAlbum(a1, a2, true))
        XCTAssertFalse(Crossfader.sameAlbum(a1, a2, false), "setting off: always fade")
        XCTAssertFalse(Crossfader.sameAlbum(a1, b, true))
        XCTAssertFalse(Crossfader.sameAlbum(track("x.mp3", ""), track("y.mp3", ""), true), "no album")
        XCTAssertFalse(Crossfader.sameAlbum(a1, nil, true), "unknown song")
        XCTAssertFalse(Crossfader.sameAlbum(track("c1.mp3", "Live", "X"), track("c2.mp3", "Live", "Y"), true),
                       "same name, other album artist")
    }
}
