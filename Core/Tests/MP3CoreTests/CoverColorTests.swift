// Port of CoverColorTest.java.
import XCTest
@testable import MP3Core

final class CoverColorTests: XCTestCase {

    private static func fill(_ n: Int, _ argb: UInt32) -> [UInt32] {
        [UInt32](repeating: argb, count: n)
    }

    private static func concat(_ parts: [UInt32]...) -> [UInt32] {
        parts.flatMap { $0 }
    }

    func testMainHueOfAMostlyBlueCover() {
        let c = CoverColor.main(Self.concat(Self.fill(600, 0xff1f4fd0), Self.fill(300, 0xff101010), Self.fill(100, 0xffd03020)))!
        XCTAssertEqual(224, c[0], accuracy: 4)
        XCTAssertTrue(c[1] > 0.7)
    }

    func testBlackBackgroundDoesNotWin() {
        // a small, strong orange logo on black: orange, not grey
        let c = CoverColor.main(Self.concat(Self.fill(900, 0xff050505), Self.fill(100, 0xffff8c1a)))!
        XCTAssertEqual(30, c[0], accuracy: 4)
    }

    func testRedAcrossTheZeroBorder() {
        let c = CoverColor.main(Self.concat(Self.fill(500, 0xffe01030), Self.fill(500, 0xffe03010)))!
        XCTAssertTrue(c[0] < 15 || c[0] > 345, "about red: \(c[0])")
    }

    func testGreyCoverHasNoColour() {
        let c = CoverColor.main(Self.concat(Self.fill(500, 0xff808080), Self.fill(500, 0xffeeeeee)))!
        XCTAssertEqual(0, c[1], accuracy: 1e-6)
        XCTAssertNil(CoverColor.main([]))
    }

    func testHsvOfPrimaries() {
        XCTAssertEqual(0, CoverColor.hsv(0xffff0000)[0], accuracy: 1e-3)
        XCTAssertEqual(120, CoverColor.hsv(0xff00ff00)[0], accuracy: 1e-3)
        XCTAssertEqual(240, CoverColor.hsv(0xff0000ff)[0], accuracy: 1e-3)
    }
}
