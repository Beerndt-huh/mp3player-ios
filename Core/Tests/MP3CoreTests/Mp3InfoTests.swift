// Port of Mp3InfoTest.java.
import XCTest
@testable import MP3Core

final class Mp3InfoTests: XCTestCase {

    private var tmp: URL!
    private var counter = 0

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Mp3InfoTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// n MPEG-1 layer III frames, 128 kbit/s, 44.1 kHz (417 bytes each); stereo or mono.
    private static func cbr(_ n: Int, _ mono: Bool) -> [UInt8] {
        var o: [UInt8] = []
        for _ in 0..<n {
            var f = [UInt8](repeating: 0, count: 417)
            f[0] = 0xFF
            f[1] = 0xFB
            f[2] = 0x90
            f[3] = mono ? 0xC0 : 0x00
            o += f
        }
        return o
    }

    private func file(_ tag: [UInt8], _ audio: [UInt8]) throws -> URL {
        counter += 1
        let f = tmp.appendingPathComponent("junit\(counter).tmp")
        try Data(tag + audio).write(to: f)
        return f
    }

    func testConstantBitrateAfterAnId3Tag() throws {
        var t = Id3.Tags()
        t.title = "x"
        let m = Mp3Info.read(try file(Id3.build(t), Mp3InfoTests.cbr(100, false)))
        XCTAssertEqual(128, m.bitrate)
        XCTAssertEqual(44100, m.sampleRate)
        XCTAssertEqual(2, m.channels)
        XCTAssertEqual(41700 * 8 / 128, m.ms)
        XCTAssertEqual(false, m.vbr)
    }

    func testXingHeaderGivesLengthAndAverage() throws {
        var a = Mp3InfoTests.cbr(20, true)
        let x = 4 + 17                                          // mono: 17 bytes of side info
        a.replaceSubrange(x..<(x + 4), with: Array("Xing".utf8))
        a[x + 7] = 3                                            // frames + bytes
        let frames = 100, bytes = 8000                          // the file holds 8340 bytes of audio
        let v: [UInt8] = [UInt8(truncatingIfNeeded: frames >> 24), UInt8(truncatingIfNeeded: frames >> 16),
                          UInt8(truncatingIfNeeded: frames >> 8), UInt8(truncatingIfNeeded: frames),
                          UInt8(truncatingIfNeeded: bytes >> 24), UInt8(truncatingIfNeeded: bytes >> 16),
                          UInt8(truncatingIfNeeded: bytes >> 8), UInt8(truncatingIfNeeded: bytes)]
        a.replaceSubrange((x + 8)..<(x + 16), with: v)
        let m = Mp3Info.read(try file([], a))
        XCTAssertEqual(1, m.channels)
        XCTAssertEqual(100 * 1152 * 1000 / 44100, m.ms)
        XCTAssertEqual(Int((8000 * 8.0 / Double(m.ms)).rounded(.toNearestOrAwayFromZero)), m.bitrate)
        XCTAssertEqual(true, m.vbr)
    }

    func testGarbageIsNotAnMp3() throws {
        var junk = [UInt8](repeating: 0, count: 5000)
        junk[100] = 0xFF
        junk[101] = 0xFB                                        // a lone sync without a following frame
        junk[102] = 0x90
        let m = Mp3Info.read(try file([], junk))
        XCTAssertEqual(0, m.bitrate)
    }
}
