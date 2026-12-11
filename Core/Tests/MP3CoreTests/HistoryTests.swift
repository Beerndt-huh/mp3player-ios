// Port of HistoryTest.java, plus historyGoesBackToItsPlace from TrashTest.java (it tests History.insert).
import XCTest
@testable import MP3Core

final class HistoryTests: XCTestCase {

    private func ids(_ a: [Any]) -> String {
        a.map { (($0 as? [String: Any])?["id"] as? String) ?? "" }.joined(separator: ",")
    }

    /// getJSONObject(i).getLong / getString.
    private func long(_ a: [Any], _ i: Int, _ key: String) -> Int? {
        let v = (a[i] as? [String: Any])?[key]
        return (v as? Int) ?? (v as? NSNumber)?.intValue
    }

    private func string(_ a: [Any], _ i: Int, _ key: String) -> String? {
        (a[i] as? [String: Any])?[key] as? String
    }

    func testNewestFirstEachSongOnceBounded() {
        var h: [Any] = []
        h = History.add(h, "a", 1)
        h = History.add(h, "b", 2)
        h = History.add(h, "a", 3)
        XCTAssertEqual("a,b", ids(h))
        XCTAssertEqual(3, long(h, 0, "t"))
        XCTAssertEqual("b", ids(History.without(h, "a")))
        for i in 0..<(History.MAX + 10) { h = History.add(h, "s\(i)", 10 + i) }
        XCTAssertEqual(History.MAX, h.count)
        XCTAssertEqual("s\(History.MAX + 9)", string(h, 0, "id"))
    }

    func testHistoryGoesBackToItsPlace() {
        let h: [Any] = [["id": "c", "t": 300] as [String: Any], ["id": "a", "t": 100] as [String: Any]]
        let back = History.insert(h, "b", 200)
        XCTAssertEqual("c", string(back, 0, "id"))
        XCTAssertEqual("b", string(back, 1, "id"))
        XCTAssertEqual("a", string(back, 2, "id"))
        XCTAssertEqual(3, History.insert(back, "b", 999).count)
    }
}
