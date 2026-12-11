import XCTest
@testable import MP3Core

final class SilenceTests: XCTestCase {
    /// 1000 Hz "sample rate" so frames are milliseconds: minimum 150, padding 20.
    private func cuts(_ parts: [(loud: Bool, ms: Int)], channels: Int = 1) -> [Range<Int64>] {
        let f = Silence.Finder(sampleRate: 1000, channels: channels)
        var s: [Float] = []
        for p in parts { s += Array(repeating: p.loud ? 0.5 : 0.001, count: p.ms * channels) }
        s.withUnsafeBufferPointer { f.add($0, frames: s.count / channels) }
        return f.cuts()
    }

    func testLongQuietStretchIsCutToItsEdges() {
        XCTAssertEqual(cuts([(true, 100), (false, 500), (true, 100)]), [120..<580])
    }

    func testShortPausesStay() {
        XCTAssertEqual(cuts([(true, 100), (false, 149), (true, 100)]), [])
    }

    func testQuietStartAndEndAreCut() {
        XCTAssertEqual(cuts([(false, 300), (true, 100), (false, 400)]), [20..<280, 420..<780])
    }

    func testOneLoudChannelIsEnough() {
        let f = Silence.Finder(sampleRate: 1000, channels: 2)
        var s: [Float] = []
        for _ in 0..<400 { s += [0, 0.2] }               // left quiet, right loud
        s.withUnsafeBufferPointer { f.add($0, frames: 400) }
        XCTAssertEqual(f.cuts(), [])
    }

    func testFedInChunksGivesTheSame() {
        let f = Silence.Finder(sampleRate: 1000, channels: 1)
        let s: [Float] = Array(repeating: 0.5, count: 100) + Array(repeating: 0, count: 500) + Array(repeating: 0.5, count: 100)
        for k in stride(from: 0, to: s.count, by: 33) {
            let n = min(33, s.count - k)
            s[k..<(k + n)].withUnsafeBufferPointer { f.add($0, frames: n) }
        }
        XCTAssertEqual(f.cuts(), [120..<580])
    }

    func testChannelArrays() {
        let f = Silence.Finder(sampleRate: 1000, channels: 2)
        let l: [Float] = Array(repeating: 0.5, count: 100) + Array(repeating: 0, count: 500)
        let r: [Float] = Array(repeating: 0, count: 600)
        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            f.add(channelData: [lp.baseAddress!, rp.baseAddress!], frames: 600)
        } }
        XCTAssertEqual(f.cuts(), [120..<580])
    }

    func testPieces() {
        XCTAssertEqual(Silence.pieces(0, 1000, cutting: []), [0..<1000])
        XCTAssertEqual(Silence.pieces(0, 1000, cutting: [100..<200, 500..<600]), [0..<100, 200..<500, 600..<1000])
        // starting inside a cut, cuts outside the range, a cut up to the end
        XCTAssertEqual(Silence.pieces(150, 900, cutting: [100..<200, 800..<1200]), [200..<800])
        XCTAssertEqual(Silence.pieces(300, 300, cutting: []), [])
    }
}
