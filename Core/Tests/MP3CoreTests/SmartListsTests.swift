// Port of SmartListsTest.java.
import XCTest
@testable import MP3Core

final class SmartListsTests: XCTestCase {

    private func ids(_ l: [Library.Track]) -> String {
        l.map { $0.id }.joined(separator: ",")
    }

    private func songs(_ names: [String]) -> [Library.Track] {
        names.map { Library.Track(URL(fileURLWithPath: $0)) }
    }

    func testMostPlayedSkipsUnplayedAndKeepsTitleOrderOnTies() {
        let plays = ["a": 1, "c": 5, "d": 1]
        XCTAssertEqual("c,a,d", ids(SmartLists.mostPlayed(songs(["a", "b", "c", "d"]), plays)))
    }

    func testMostPlayedIsBounded() {
        var names: [String] = []
        var plays: [String: Int] = [:]
        for i in 0..<(SmartLists.MAX + 5) {
            names.append("s\(i)")
            plays["s\(i)"] = 1
        }
        XCTAssertEqual(SmartLists.MAX, SmartLists.mostPlayed(songs(names), plays).count)
    }

    func testHistoryKeepsItsOrder() {
        XCTAssertEqual(["b", "a"], SmartLists.historyIds("[{\"id\":\"b\",\"t\":2},{\"id\":\"a\",\"t\":1}]"))
    }
}
