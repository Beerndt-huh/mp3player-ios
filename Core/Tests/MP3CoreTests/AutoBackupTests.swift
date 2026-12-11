// Port of AutoBackupTest.java, plus the run itself into a plain folder (the app resolves the picked one).
import XCTest
@testable import MP3Core

final class AutoBackupTests: XCTestCase {

    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("AutoBackupTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    func testNamesSortByDate() {
        let a = AutoBackup.fileName(1_700_000_000_000), b = AutoBackup.fileName(1_700_000_000_000 + AutoBackup.EVERY_MS)
        XCTAssertTrue(a.hasPrefix(AutoBackup.PREFIX) && a.hasSuffix(".zip"))
        XCTAssertTrue(a < b)
    }

    func testKeepsTheNewestThreeAndNothingElseIsTouched() {
        XCTAssertEqual(["MP3 Player auto-backup 2026-01-01 0300.zip", "MP3 Player auto-backup 2026-01-08 0300.zip"],
                       AutoBackup.toDelete([
                           "MP3 Player auto-backup 2026-01-15 0300.zip",
                           "MP3 Player auto-backup 2026-01-01 0300.zip",
                           "MP3 Player backup 2025-12-24.zip",                    // made by hand: stays
                           "notes.txt",
                           "MP3 Player auto-backup 2026-01-29 0300.zip",
                           "MP3 Player auto-backup 2026-01-08 0300.zip",
                           "MP3 Player auto-backup 2026-01-22 0300.zip"], 3))
        XCTAssertEqual([], AutoBackup.toDelete(["MP3 Player auto-backup 2026-01-01 0300.zip"], 3))
    }

    func testDueOnceAWeek() {
        let now = 1_800_000_000_000
        XCTAssertTrue(AutoBackup.due(0, now), "never made")
        XCTAssertFalse(AutoBackup.due(now - 24 * 3600 * 1000, now))
        XCTAssertTrue(AutoBackup.due(now - AutoBackup.EVERY_MS, now))
        XCTAssertTrue(AutoBackup.due(now - AutoBackup.EVERY_MS + 30 * 60 * 1000, now), "the job runs a little early")
        XCTAssertTrue(AutoBackup.due(now + 3600 * 1000, now), "clock went back")
    }

    func testRunWritesWeeklyAndKeepsTheLastThree() throws {
        let state = root.appendingPathComponent("state"), folder = root.appendingPathComponent("folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: state)
        let ab = AutoBackup(state)
        XCTAssertFalse(ab.run(folder, true, lib, stateDir: state, app: "a", version: "v"), "off: nothing")
        ab.setFolder("Ym9va21hcms=", "Backups")
        XCTAssertTrue(ab.on())
        XCTAssertEqual("Backups", ab.info()["folder"] as? String)
        XCTAssertEqual(0, ab.info()["last"] as? Int)
        try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let day = 24 * 3600 * 1000, t0 = 1_800_000_000_000
        XCTAssertTrue(ab.run(folder, false, lib, stateDir: state, app: "a", version: "v", now: t0))
        XCTAssertFalse(ab.run(folder, false, lib, stateDir: state, app: "a", version: "v", now: t0 + day), "not due")
        for w in 1...4 { XCTAssertTrue(ab.run(folder, false, lib, stateDir: state, app: "a", version: "v", now: t0 + w * 7 * day)) }
        let names = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(4, names.count)
        XCTAssertTrue(names.contains("notes.txt"))
        XCTAssertTrue(names.contains(AutoBackup.fileName(t0 + 4 * 7 * day)))
        XCTAssertFalse(names.contains(AutoBackup.fileName(t0 + 7 * day)))
        XCTAssertEqual(t0 + 4 * 7 * day, ab.info()["last"] as? Int)
        XCTAssertNotNil(try Backup.peek(folder.appendingPathComponent(AutoBackup.fileName(t0 + 4 * 7 * day))))

        // a folder that went away: the error is kept for the page
        XCTAssertFalse(ab.run(root.appendingPathComponent("gone"), true, lib, stateDir: state, app: "a", version: "v"))
        XCTAssertNotEqual("", ab.info()["error"] as? String)
        ab.stop()
        XCTAssertFalse(ab.on())
        XCTAssertEqual("", ab.info()["folder"] as? String)
    }
}
