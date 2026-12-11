// Port of TrashTest.java. (historyGoesBackToItsPlace tests History.insert and belongs to the History port.)
import XCTest
@testable import MP3Core

final class TrashTests: XCTestCase {

    private var root: URL!
    private var music: URL!
    private var trash: Trash!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TrashTests-\(UUID().uuidString)")
        music = root.appendingPathComponent("music")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        trash = Trash(root.appendingPathComponent("trash"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func song(_ name: String, _ content: String) throws -> URL {
        let f = music.appendingPathComponent(name)
        try Data(content.utf8).write(to: f)
        return f
    }

    private func text(_ f: URL) throws -> String {
        String(decoding: try Data(contentsOf: f), as: UTF8.self)
    }

    /// JSONObject.getLong / getBoolean on a value that may have been read back from the index file.
    private func long(_ v: Any?) -> Int? {
        (v as? Int) ?? (v as? NSNumber)?.intValue
    }

    private func bool(_ v: Any?) -> Bool? {
        (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }

    /// JSONArray.toString().
    private func json(_ a: [Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: a), as: UTF8.self)
    }

    func testDeleteAndRestoreKeepTheExtras() throws {
        let f = try song("a.mp3", "AAAA")
        let key = trash.put(f, 1000, ["fav": true, "playlists": [["id": "p1", "pos": 2]]])
        XCTAssertNotNil(key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path), "moved out of the library")
        let l = trash.list()
        XCTAssertEqual(1, l.count)
        XCTAssertEqual("a.mp3", l[0]["id"] as? String)
        XCTAssertEqual(4, long(l[0]["size"]))
        let back = try XCTUnwrap(trash.restore(key!, music))
        XCTAssertEqual("a.mp3", back["id"] as? String)
        XCTAssertEqual(true, bool(back["fav"]))
        XCTAssertEqual("AAAA", try text(f))
        XCTAssertEqual(0, trash.list().count)
        XCTAssertNil(try trash.restore(key!, music), "only once")
    }

    func testTheSameSongTwiceAndANewSongWithItsName() throws {
        trash.put(try song("a.mp3", "old"), 1000, nil)
        trash.put(try song("a.mp3", "newer"), 2000, nil)
        XCTAssertEqual(2000, long(trash.list()[0]["at"]), "newest first")
        let e = try XCTUnwrap(trash.newest("a.mp3"))
        XCTAssertEqual(2000, long(e["at"]))
        try song("a.mp3", "imported meanwhile")
        let back = try XCTUnwrap(trash.restore(try XCTUnwrap(e["key"] as? String), music))
        XCTAssertEqual("a (2).mp3", back["id"] as? String)
        XCTAssertEqual("imported meanwhile", try text(music.appendingPathComponent("a.mp3")))
        XCTAssertEqual("newer", try text(music.appendingPathComponent("a (2).mp3")))
    }

    func testPurgeRemovesOldEntriesOrAll() throws {
        let day = 24 * 3600 * 1000
        trash.put(try song("old.mp3", "x"), 0, nil)
        trash.put(try song("new.mp3", "y"), 25 * day, nil)
        XCTAssertEqual(["old.mp3"], trash.purge(31 * day, false))
        XCTAssertEqual(1, trash.list().count)
        XCTAssertEqual(["new.mp3"], trash.purge(31 * day, true))
        XCTAssertEqual(0, trash.list().count)
        let left = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("trash").path)
        XCTAssertEqual([Trash.index], left, "only the index")
    }

    func testInsertAtPutsTheSongBackInPlace() throws {
        let items: [Any] = ["x", "y"]
        XCTAssertEqual("[\"x\",\"a\",\"y\"]", try json(Trash.insertAt(items, "a", 1)))
        XCTAssertEqual("[\"x\",\"y\",\"a\"]", try json(Trash.insertAt(items, "a", 9)))
        XCTAssertEqual("[\"x\",\"y\"]", try json(Trash.insertAt(items, "y", 0)), "already there")
    }
}
