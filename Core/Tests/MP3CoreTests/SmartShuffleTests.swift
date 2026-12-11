// Port of SmartShuffleTest.java.
import XCTest
@testable import MP3Core

/// A seeded generator, in place of `new Random(seed)` (SplitMix64).
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}

final class SmartShuffleTests: XCTestCase {

    private static func zeros(_ n: Int) -> [Int] {
        [Int](repeating: 0, count: n)
    }

    func testEverySongOnceAndTheCurrentOneFirst() {
        let a = ["x", "y", "z", "x", "y", "z", "w"]
        for seed in UInt64(0)..<50 {
            var rnd = SeededRandom(seed)
            let o = SmartShuffle.order(a, Self.zeros(7), 3, &rnd)
            XCTAssertEqual(3, o[0])
            XCTAssertEqual(7, Set(o).count)
        }
    }

    func testTheSameArtistDoesNotPlayTwiceInARowWhenAvoidable() {
        // 6 by A, 4 by B, 3 by C: always possible
        var a: [String] = []
        for _ in 0..<6 { a.append("a") }
        for _ in 0..<4 { a.append("b") }
        for _ in 0..<3 { a.append("c") }
        for seed in UInt64(0)..<200 {
            var rnd = SeededRandom(seed)
            let o = SmartShuffle.order(a, Self.zeros(a.count), 0, &rnd)
            for i in 1..<o.count {
                XCTAssertTrue(a[o[i]] != a[o[i - 1]], "seed \(seed) at \(i)")
            }
        }
        // unknown artists may follow each other
        var rnd = SeededRandom(1)
        let o = SmartShuffle.order(["", "", ""], Self.zeros(3), 0, &rnd)
        XCTAssertEqual(3, o.count)
    }

    func testRarelyHeardSongsComeEarlierOnAverage() {
        let n = 20
        var a: [String] = []
        var plays: [Int] = []
        for i in 0..<n {
            a.append("artist\(i)")
            plays.append(i < 10 ? 0 : 50)                     // the second half was heard a lot
        }
        var fresh = 0.0, heard = 0.0
        for seed in UInt64(0)..<300 {
            var rnd = SeededRandom(seed)
            let o = SmartShuffle.order(a, plays, -1, &rnd)
            for p in 0..<o.count {
                if o[p] < 10 { fresh += Double(p) } else { heard += Double(p) }
            }
        }
        XCTAssertTrue(fresh < heard * 0.7, "fresh songs earlier: \(fresh) vs \(heard)")
    }
}
