// The downloader's proof of concept, inside the app in the simulator: Python starts, its HTTPS works, the WebKit
// plugin runs JavaScript, and yt-dlp downloads the audio of a short video. YouTube often refuses data-centre
// machines like CI's ("confirm you're not a bot"): then the download test is skipped, not failed, and the phone
// has the last word (mp3player://download?url=… opens the download dialog).
import XCTest
@testable import MP3Player

final class YouTubeDLTests: XCTestCase {

    /// "Me at the zoo": 19 seconds, the first YouTube video.
    static let video = "https://www.youtube.com/watch?v=jNQXAC9IVRw"

    /// Runs a call off the main thread while the main run loop keeps going (the WebKit plugin needs it).
    private func call(_ function: String, _ argument: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        let done = expectation(description: function)
        nonisolated(unsafe) var result: Result<[String: Any], Error> = .failure(YouTubeDL.Failure(message: "timeout"))
        DispatchQueue.global().async {
            result = Result { try YouTubeDL.call(function, argument) }
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        return try result.get()
    }

    private func show(_ name: String, _ r: [String: Any]) {
        print("---- \(name)")
        for (k, v) in r.sorted(by: { $0.key < $1.key }) where k != "log" { print("\(k): \(v)") }
        for line in r["log"] as? [String] ?? [] { print("  | \(line.prefix(400))") }
    }

    func testPythonHttpsAndWebKit() throws {
        let r = try call("probe", ["webkit": true], timeout: 120)
        show("probe", r)
        XCTAssertNil(r["error"])
        XCTAssertEqual(r["platform"] as? String, "ios")
        XCTAssertEqual(r["https"] as? Int, 204, "HTTPS with certifi")
        XCTAssertEqual((r["webkit"] as? NSNumber)?.intValue, 42, "JavaScript in WebKit from Python")
    }

    /// Whatever client yt-dlp picks.
    func testAudioDownload() throws {
        try download(clients: nil)
    }

    /// The mobile web client only works once YouTube's JavaScript challenges are answered (without a runtime
    /// yt-dlp says "n challenge solving failed"): this is the WebKit plugin's real test. The download itself may
    /// still be refused for other reasons (bot checks, SABR), so only the challenge part has to pass here.
    func testJavaScriptChallengeInWebKit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try call("audio", ["url": Self.video, "dir": dir.path, "clients": ["mweb"]], timeout: 300)
        show("audio mweb", r)
        let log = r["log"] as? [String] ?? []
        if let e = r["error"] as? String, e.contains("not a bot") || e.contains("Sign in to confirm") {
            throw XCTSkip("YouTube refuses this machine: \(e)")
        }
        XCTAssertTrue(log.contains { $0.contains("apple-webkit-jsi-") && $0.contains("(external)") },
                      "the WebKit challenge provider is available")
        XCTAssertTrue(log.contains { $0.contains("Solving JS challenges using apple-webkit-jsi") },
                      "YouTube's challenges went to WebKit")
        XCTAssertFalse(log.contains { $0.contains("challenge solving failed") }, "and were answered")
    }

    private func download(clients: [String]?) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var arg: [String: Any] = ["url": Self.video, "dir": dir.path, "cache": YouTubeDL.cache.path]
        if let clients { arg["clients"] = clients }
        let r = try call("audio", arg, timeout: 300)
        show("audio \(clients ?? ["auto"])", r)
        if let e = r["error"] as? String {
            if e.contains("not a bot") || e.contains("Sign in to confirm") {
                throw XCTSkip("YouTube refuses this machine: \(e)")
            }
            XCTFail(e)
            return
        }
        let file = try XCTUnwrap(r["file"] as? String)
        let size = (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(size, 100_000, "about 300 kB of AAC")
        XCTAssertEqual(r["title"] as? String, "Me at the zoo")
    }
}
