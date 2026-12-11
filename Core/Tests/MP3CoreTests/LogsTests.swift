import XCTest
@testable import MP3Core

final class LogsTests: XCTestCase {
    func testKeepsTheLastEntriesWithLevel() {
        for i in 0..<100 { Logs.i("entry \(i)") }
        Logs.w("broken", NSError(domain: "x", code: 1))
        let r = Logs.recent()
        XCTAssertEqual(r.count, Logs.keep)
        XCTAssertTrue(r.last!.contains(" W broken: "))
        XCTAssertTrue(r.first!.hasSuffix(" I entry 21"))
    }
}
