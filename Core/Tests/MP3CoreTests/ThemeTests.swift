// Port of ThemeTest.java.
import XCTest
@testable import MP3Core

final class ThemeTests: XCTestCase {

    func testHexRoundTrip() {
        XCTAssertEqual("#1ed760", Theme.hex(0xff1ed760))
        XCTAssertEqual(0xff1ed760, Theme.parse("#1ED760"))
        XCTAssertEqual(-1, Theme.parse("1ed760"))
        XCTAssertEqual(-1, Theme.parse(nil))
        XCTAssertEqual(-1, Theme.parse("#12345"))
    }

    func testTextOnAccent() {
        XCTAssertEqual("#000000", Theme.onColor(0xff1ed760), "bright green takes black text")
        XCTAssertEqual("#ffffff", Theme.onColor(0xff0f8a3c), "dark green takes white text")
        XCTAssertEqual("#ffffff", Theme.onColor(0xff3f51b5))
        XCTAssertEqual("#000000", Theme.onColor(0xffffd8e4))
    }

    func testLightBackgrounds() {
        XCTAssertTrue(Theme.isLight(0xfff7f7f7))
        XCTAssertFalse(Theme.isLight(0xff121212))
        XCTAssertEqual(1.0, Theme.luminance(0xffffffff), accuracy: 1e-9)
        XCTAssertEqual(0.0, Theme.luminance(0xff000000), accuracy: 1e-9)
    }
}
