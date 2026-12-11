// Port of CrashLogTest.java. Swift has no Throwable: the trace is the text the app builds from the exception.
import XCTest
@testable import MP3Core

final class CrashLogTests: XCTestCase {

    func testReportHasWhenWhatAndWhere() throws {
        let r = CrashLog.report("main", 0, "2.3", "NSInvalidArgumentException: boom\n0 MP3Player 0x1 main")
        let first = String(r[..<r.firstIndex(of: "\n")!])
        XCTAssertNotNil(first.range(of: "^\\d{4}-\\d\\d-\\d\\d \\d\\d:\\d\\d:\\d\\d · version 2\\.3 · thread main$",
                                    options: .regularExpression), first)
        XCTAssertTrue(r.contains("NSInvalidArgumentException: boom"))
        XCTAssertTrue(r.contains("MP3Player 0x1 main"))
    }

    func testLongTracesAreCut() {
        let deep = (0..<2000).map { "\($0) a.B\($0) m (B.swift:\($0))" }.joined(separator: "\n")
        let r = CrashLog.report("t", 0, "1", "x\n" + deep)
        XCTAssertTrue(r.utf16.count < CrashLog.MAX + 200)
        XCTAssertTrue(r.hasSuffix("…"))
    }

    func testTheNoteIsNewOnceAndCanBeCleared() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CrashLogTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual("", CrashLog.last(dir))
        XCTAssertFalse(CrashLog.takeNew(dir))
        CrashLog.write(dir, "boom")
        XCTAssertEqual("boom", CrashLog.last(dir))
        XCTAssertTrue(CrashLog.takeNew(dir))
        XCTAssertFalse(CrashLog.takeNew(dir), "only once")
        XCTAssertEqual("boom", CrashLog.last(dir), "the report stays")
        XCTAssertNotNil(CrashLog.written(dir))
        CrashLog.write(dir, "boom, with more detail", markNew: false)
        XCTAssertFalse(CrashLog.takeNew(dir), "told already")
        XCTAssertEqual("boom, with more detail", CrashLog.last(dir))
        CrashLog.clear(dir)
        XCTAssertNil(CrashLog.written(dir))
        XCTAssertEqual("", CrashLog.last(dir))
    }
}
