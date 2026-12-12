// The download jobs in the simulator without YouTube: the yt-dlp step is replaced by a local .m4a (AAC, made with
// AVAudioFile), the rest is the real thing: LAME conversion, tags and cover, the file in the library, the job events
// the page gets, cancel and retry. Also the download links and the bundled yt-dlp's version.
import XCTest
import AVFoundation
import UIKit
import MP3Core
@testable import MP3Player

final class DownloadServiceTests: XCTestCase {
    private var dir: URL!
    private var lib: Library!
    private var fixture: URL!
    private let events = Events()

    /// The job events in order, from the worker's thread.
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String: Any]] = []
        func add(_ e: [String: Any]) { lock.lock(); list.append(e); lock.unlock() }
        func all(_ id: String) -> [[String: Any]] {
            lock.lock(); defer { lock.unlock() }
            return list.filter { $0["id"] as? String == id }
        }
        func states(_ id: String) -> [String] { all(id).compactMap { $0["state"] as? String } }
        func last(_ id: String) -> [String: Any]? { all(id).last }
    }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        lib = Library(musicDir: dir.appendingPathComponent("Music"), stateDir: dir.appendingPathComponent("state"))
        fixture = dir.appendingPathComponent("tone.m4a")
        try makeM4a(fixture, seconds: 3)
    }

    override func tearDownWithError() throws {
        Net.transport = nil
        Net.offline = false
        try? FileManager.default.removeItem(at: dir)
    }

    /// A 440 Hz tone as AAC in .m4a, what yt-dlp leaves behind for YouTube.
    private func makeM4a(_ url: URL, seconds: Int) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                       AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let frames = AVAudioFrameCount(44100 * seconds)
        do {
            // the file is finished when it goes out of scope
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buf.frameLength = frames
            for ch in 0..<Int(file.processingFormat.channelCount) {
                let p = buf.floatChannelData![ch]
                for i in 0..<Int(frames) { p[i] = 0.3 * sin(2 * .pi * 440 * Float(i) / 44100) }
            }
            try file.write(from: buf)
        }
    }

    /// A worker whose yt-dlp step copies the fixture (after `before`, which may block or throw).
    private func worker(before: @escaping (String) throws -> Void = { _ in }) -> DownloadWorker {
        let w = DownloadWorker(library: lib) { [events] e in events.add(e) }
        let source: URL = fixture
        w.fetch = { url, work, _, progress in
            try before(url)
            progress(50)
            let audio = work.appendingPathComponent("audio.m4a")
            try FileManager.default.copyItem(at: source, to: audio)
            return audio
        }
        return w
    }

    /// Waits until the job's last event has one of these states.
    private func wait(_ id: String, for states: Set<String>, timeout: TimeInterval = 60) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let s = events.last(id)?["state"] as? String, states.contains(s) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("\(id) never reached \(states): \(events.states(id))")
    }

    private func jpeg(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { c in
            UIColor.red.setFill()
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return img.jpegData(compressionQuality: 0.9)!
    }

    func testDownloadIsConvertedTaggedAndInTheLibrary() throws {
        let cover = jpeg(width: 300, height: 200)
        var asked: String?
        Net.transport = { r in asked = r.url?.absoluteString; return Net.Response(status: 200, body: cover) }
        let w = worker()
        let id = w.jobs.enqueue(["url": "https://www.youtube.com/watch?v=x", "title": "Pulse ", "artist": "Neon Hearts",
                                 "album": "Night", "albumArtist": "Neon Hearts", "track": 3, "disc": 1,
                                 "cover": "https://example.org/cover.jpg"])
        w.start(id)
        wait(id, for: ["done", "error", "cancelled"])

        let states = events.states(id)
        XCTAssertEqual(states.first, "downloading")
        XCTAssertEqual(Array(states.drop(while: { $0 == "downloading" })), ["converting", "tagging", "done"],
                       "\(states)")
        let done = try XCTUnwrap(events.last(id))
        XCTAssertEqual(done["state"] as? String, "done", "\(done)")
        XCTAssertEqual(done["pct"] as? Int, 100)
        XCTAssertEqual(done["message"] as? String, "")
        XCTAssertEqual(done["title"] as? String, "Pulse ")
        XCTAssertEqual(done["artist"] as? String, "Neon Hearts")
        XCTAssertNil(done["req"])
        XCTAssertEqual(done["file"] as? String, "Neon Hearts - Pulse.mp3")
        XCTAssertEqual(asked, "https://example.org/cover.jpg")

        let file = dir.appendingPathComponent("Music/Neon Hearts - Pulse.mp3")
        let t = Id3.read(file)
        XCTAssertEqual(t.title, "Pulse")
        XCTAssertEqual(t.artist, "Neon Hearts")
        XCTAssertEqual(t.album, "Night")
        XCTAssertEqual(t.albumArtist, "Neon Hearts")
        XCTAssertEqual(t.track, 3)
        XCTAssertEqual(t.disc, 1)
        let pic = try XCTUnwrap(Id3.readCover(file), "the cover is in the file")
        if TagFixer.squareJpeg != nil, let img = UIImage(data: Data(pic)) {
            XCTAssertEqual(img.size.width, img.size.height, "squared like the other covers")
        }
        let info = Mp3Info.read(file)
        XCTAssertGreaterThan(info.ms, 2500, "the whole tone: \(info.ms) ms")
        XCTAssertTrue(lib.scan().contains { $0.id == "Neon Hearts - Pulse.mp3" }, "the library knows it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DownloadWorker.work.appendingPathComponent(id).path),
                       "the work folder is gone")
        XCTAssertEqual(w.jobs.list().first?["state"] as? String, "done", "dlJobs")

        // the same song again gets its own file, as on Android
        let again = w.jobs.enqueue(["url": "u", "title": "Pulse", "artist": "Neon Hearts", "cover": ""])
        w.start(again)
        wait(again, for: ["done", "error", "cancelled"])
        XCTAssertEqual(events.last(again)?["file"] as? String, "Neon Hearts - Pulse (2).mp3")
    }

    func testCancelWhileDownloadingThenRetry() throws {
        let w = worker()
        let id = w.jobs.enqueue(["url": "u", "title": "Song", "artist": "A"])
        let real = w.fetch
        var first = true
        w.fetch = { url, work, run, progress in
            if first {
                // stand-in for yt-dlp: stops at its next progress report once cancelled
                first = false
                let end = Date().addingTimeInterval(30)
                while !w.jobs.isCancelled(id) && Date() < end { Thread.sleep(forTimeInterval: 0.02) }
                throw DownloadWorker.Cancelled()
            }
            return try real(url, work, run, progress)
        }
        w.start(id)
        wait(id, for: ["downloading"])
        w.cancel(id)
        wait(id, for: ["cancelled", "error", "done"])
        let e = try XCTUnwrap(events.last(id))
        XCTAssertEqual(e["state"] as? String, "cancelled")
        XCTAssertEqual(e["message"] as? String, "")
        XCTAssertEqual(e["pct"] as? Int, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Music").path)
            .isEmpty)

        XCTAssertTrue(w.jobs.retry(id))
        w.start(id)
        wait(id, for: ["done", "error"])
        XCTAssertEqual(events.last(id)?["state"] as? String, "done")
        XCTAssertEqual(events.last(id)?["file"] as? String, "A - Song.mp3")
    }

    func testCancelWhileConverting() throws {
        // a long tone, so the converter is still busy when the cancel comes
        try FileManager.default.removeItem(at: fixture)
        try makeM4a(fixture, seconds: 120)
        let w = worker()
        let id = w.jobs.enqueue(["url": "u", "title": "Long"])
        w.start(id)
        wait(id, for: ["converting", "done"])
        w.cancel(id)
        wait(id, for: ["cancelled", "error", "done"], timeout: 120)
        XCTAssertEqual(events.last(id)?["state"] as? String, "cancelled", "\(events.states(id))")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Music").path)
            .isEmpty)
    }

    func testQueuedJobCancelledNeverStarts() {
        let release = DispatchSemaphore(value: 0)
        let w = worker { url in if url == "first" { _ = release.wait(timeout: .now() + 30) } }
        let a = w.jobs.enqueue(["url": "first", "title": "One"])
        let b = w.jobs.enqueue(["url": "second", "title": "Two"])
        w.start(a)
        w.start(b)
        wait(a, for: ["downloading"])
        XCTAssertEqual(w.jobs.state(b), "queued", "one download at a time")
        w.cancel(b)
        XCTAssertEqual(w.jobs.state(b), "cancelled")
        release.signal()
        wait(a, for: ["done", "error"])
        XCTAssertEqual(events.last(a)?["state"] as? String, "done")
        // a job queued after b runs, so the worker is through with b: skipped without an event, as on Android
        let c = w.jobs.enqueue(["url": "third", "title": "Three"])
        w.start(c)
        wait(c, for: ["done", "error"])
        XCTAssertTrue(events.all(b).isEmpty, "\(events.all(b))")
        XCTAssertEqual(w.jobs.state(b), "cancelled")
    }

    func testFailuresBecomeMessages() throws {
        let w = worker { _ in throw YouTubeDL.Failure(message: "This video is unavailable") }
        let id = w.jobs.enqueue(["url": "u", "title": "Gone"])
        w.start(id)
        wait(id, for: ["error", "done"])
        XCTAssertEqual(events.last(id)?["state"] as? String, "error")
        XCTAssertEqual(events.last(id)?["message"] as? String, "This video is unavailable")
        XCTAssertEqual(events.last(id)?["pct"] as? Int, 0)

        // offline mode refuses before yt-dlp runs, as Android's Net.check
        Net.offline = true
        let ok = worker()
        let off = ok.jobs.enqueue(["url": "u", "title": "Offline"])
        ok.start(off)
        wait(off, for: ["error", "done"])
        XCTAssertEqual(events.last(off)?["message"] as? String, Net.OfflineError().localizedDescription)
    }

    func testDownloadLinks() throws {
        _ = YouTubeDL.takeSharedLink()
        let link = try XCTUnwrap(URL(string: "mp3player://download?url=https%3A%2F%2Fyoutu.be%2FjNQXAC9IVRw%3Fsi%3Dx"))
        XCTAssertTrue(YouTubeDL.open(link))
        XCTAssertEqual(YouTubeDL.takeSharedLink(), "https://youtu.be/jNQXAC9IVRw?si=x")
        XCTAssertEqual(YouTubeDL.takeSharedLink(), "", "once")
        // the old name, and shared text with the link inside
        let old = try XCTUnwrap(URL(string:
            "mp3player://youtube?url=Listen%20https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabc"))
        XCTAssertTrue(YouTubeDL.open(old))
        XCTAssertEqual(YouTubeDL.takeSharedLink(), "https://www.youtube.com/watch?v=abc")
        XCTAssertFalse(YouTubeDL.open(URL(fileURLWithPath: "/tmp/song.mp3")), "files are imported")
        XCTAssertFalse(YouTubeDL.open(try XCTUnwrap(URL(string: "mp3player://other?url=https://x.y"))))
    }

    @MainActor
    func testBundledVersion() {
        let v = DownloadService.version
        XCTAssertNotNil(v.range(of: "^[0-9]{4}\\.[0-9]{2}\\.[0-9]{2}", options: .regularExpression), v)
    }
}
