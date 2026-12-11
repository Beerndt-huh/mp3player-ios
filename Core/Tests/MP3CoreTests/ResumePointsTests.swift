// Port of ResumePointsTest.java, plus a test of the file (iOS only).
import XCTest
@testable import MP3Core

final class ResumePointsTests: XCTestCase {

    private static let LONG = 45 * 60_000

    func testOnlyLongSongsInTheMiddle() {
        XCTAssertEqual(0, ResumePoints.decide(5 * 60_000, 120_000))       // a normal song
        XCTAssertEqual(0, ResumePoints.decide(Self.LONG, 30_000))         // just started
        XCTAssertEqual(1, ResumePoints.decide(Self.LONG, 20 * 60_000))
        XCTAssertEqual(-1, ResumePoints.decide(Self.LONG, Self.LONG - 30_000))   // finished: start over next time
    }

    func testKeepsTheNewestAndForgetsFinishedSongs() throws {
        var l: [Any] = []
        l = ResumePoints.update(l, "book.mp3", Self.LONG, 600_000)
        l = ResumePoints.update(l, "mix.mp3", Self.LONG, 900_000)
        l = ResumePoints.update(l, "book.mp3", Self.LONG, 700_000)
        XCTAssertEqual(700_000, ResumePoints.find(l, "book.mp3"))
        XCTAssertEqual(2, l.count)
        XCTAssertEqual("book.mp3", (l[1] as? [Any])?[0] as? String)
        l = ResumePoints.update(l, "book.mp3", Self.LONG, Self.LONG - 1000)
        XCTAssertEqual(0, ResumePoints.find(l, "book.mp3"))
        for i in 0..<(ResumePoints.MAX + 3) { l = ResumePoints.update(l, "s\(i)", Self.LONG, 120_000) }
        XCTAssertEqual(ResumePoints.MAX, l.count)
        XCTAssertEqual(0, ResumePoints.find(l, "mix.mp3"), "oldest gone")
        XCTAssertEqual(120_000, ResumePoints.find(l, "s\(ResumePoints.MAX + 2)"))
    }

    // ------------------------------------------------------------ iOS only

    func testPositionsAreKeptInTheAndroidShape() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ResumePointsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = ResumePoints(dir)
        XCTAssertEqual(0, r.get("book.mp3"))
        r.save("song.mp3", 4 * 60_000, 120_000)                          // short: nothing written
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.file.path))
        r.save("book.mp3", Self.LONG, 600_000)
        XCTAssertEqual(600_000, ResumePoints(dir).get("book.mp3"))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: r.file)) as? [String: Any])
        XCTAssertEqual("resume.json", r.file.lastPathComponent)
        XCTAssertEqual("[[\"book.mp3\",600000]]", o["points"] as? String)
        r.save("book.mp3", Self.LONG, Self.LONG)
        XCTAssertEqual(0, r.get("book.mp3"), "finished")
    }
}
