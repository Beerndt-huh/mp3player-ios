// Port of FolderExportTest.java, plus an export into a plain folder (the app hands over the picked one).
import XCTest
@testable import MP3Core

/// Folder and file names used when playlists are exported as folders.
final class FolderExportTests: XCTestCase {

    func testFolderNamesAreSafe() {
        XCTAssertEqual("Morning run", FolderExport.folderName("Morning run"))
        XCTAssertEqual("AC_DC mix", FolderExport.folderName("AC/DC mix"))
        XCTAssertEqual("Why_", FolderExport.folderName("Why?"))
        XCTAssertEqual("hidden", FolderExport.folderName("..hidden.."))
        XCTAssertEqual("Playlist", FolderExport.folderName(""))
        XCTAssertEqual("Playlist", FolderExport.folderName("  . "))
        XCTAssertEqual("Playlist", FolderExport.folderName(nil))
    }

    func testFilesAreNumberedInPlaylistOrder() {
        XCTAssertEqual("01 - Song.mp3", FolderExport.fileName(1, 9, "Song.mp3"))
        XCTAssertEqual("12 - Song.mp3", FolderExport.fileName(12, 40, "Song.mp3"))
        XCTAssertEqual("007 - Song.mp3", FolderExport.fileName(7, 120, "Song.mp3"))
        XCTAssertEqual("01 - A_B.mp3", FolderExport.fileName(1, 3, "A/B.mp3"))
    }

    func testExportCopiesInOrderAndNeverOverwrites() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FolderExportTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: root.appendingPathComponent("state"))
        for n in ["a.mp3", "b.mp3"] { try Data(n.utf8).write(to: lib.musicDir().appendingPathComponent(n)) }
        lib.scan()
        let target = root.appendingPathComponent("target")
        try fm.createDirectory(at: target.appendingPathComponent("Run"), withIntermediateDirectories: true)
        var steps: [String] = []
        let r = FolderExport.run(lib, target, [
            FolderExport.Group("Run", ["b.mp3", "gone.mp3", "a.mp3"]),
            FolderExport.Group("Empty", ["gone.mp3"]),
        ]) { d, t, _ in steps.append("\(d)/\(t)") }
        XCTAssertEqual(1, r.folders)
        XCTAssertEqual(2, r.files)
        XCTAssertEqual(0, r.failed)
        XCTAssertEqual(2, r.missing)
        XCTAssertEqual(["1/2", "2/2"], steps)
        let made = target.appendingPathComponent("Run (1)")
        XCTAssertEqual(["01 - b.mp3", "02 - a.mp3"], try fm.contentsOfDirectory(atPath: made.path).sorted())
        XCTAssertEqual("b.mp3", String(decoding: try Data(contentsOf: made.appendingPathComponent("01 - b.mp3")), as: UTF8.self))
        XCTAssertEqual([], try fm.contentsOfDirectory(atPath: target.appendingPathComponent("Run").path), "left alone")
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("Empty").path))
    }
}
