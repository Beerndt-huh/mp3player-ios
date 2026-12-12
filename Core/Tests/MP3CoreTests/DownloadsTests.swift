// The downloader's bookkeeping (DownloadService.java's jobs) and the mapping from yt-dlp's answers to what the page
// gets (MainActivity's dl* methods, Downloader.info), plus linkInSharedText from DownloadLogicTest.java.
import XCTest
@testable import MP3Core

final class DownloadsTests: XCTestCase {

    func testLinkInSharedText() {
        XCTAssertEqual("https://youtu.be/abc123?si=x", Downloads.linkIn("Check this out https://youtu.be/abc123?si=x"))
        XCTAssertEqual("https://www.youtube.com/watch?v=abc", Downloads.linkIn("https://www.youtube.com/watch?v=abc"))
        XCTAssertEqual("http://a.b/c", Downloads.linkIn("x http://a.b/c\tmore"))
        XCTAssertNil(Downloads.linkIn("no link here"))
        XCTAssertNil(Downloads.linkIn(nil))
    }

    func testTagsAndFileName() {
        let t = Downloads.tags(["title": " Back in Black ", "artist": "AC/DC", "album": "Back in Black",
                                "albumArtist": "AC/DC", "track": 6, "disc": "1", "cover": "https://x/y.jpg"])
        XCTAssertEqual(t.title, "Back in Black")
        XCTAssertEqual(t.artist, "AC/DC")
        XCTAssertEqual(t.album, "Back in Black")
        XCTAssertEqual(t.albumArtist, "AC/DC")
        XCTAssertEqual(t.track, 6)
        XCTAssertEqual(t.disc, 1)
        XCTAssertNil(t.cover)
        XCTAssertEqual(Downloads.fileName(t), "AC_DC - Back in Black.mp3")
        XCTAssertEqual(Downloads.fileName(Downloads.tags(["title": "Solo"])), "Solo.mp3")
        XCTAssertEqual(Downloads.fileName(Downloads.tags([:])), "Download.mp3")
    }

    func testPlaylistItemRequest() throws {
        let r = try XCTUnwrap(Downloads.request(fromPlaylistItem: [
            "url": "https://www.youtube.com/watch?v=a", "title": "Neon Hearts - Pulse (Official Video)",
            "channel": "Neon Hearts VEVO", "thumb": "https://i.ytimg.com/a.jpg"]))
        XCTAssertEqual(r["artist"] as? String, "Neon Hearts")
        XCTAssertEqual(r["title"] as? String, "Pulse")
        XCTAssertEqual(r["album"] as? String, "")
        XCTAssertEqual(r["albumArtist"] as? String, "")
        XCTAssertEqual(r["track"] as? Int, 0)
        XCTAssertEqual(r["disc"] as? Int, 0)
        XCTAssertEqual(r["cover"] as? String, "https://i.ytimg.com/a.jpg", "the thumbnail without a chosen cover")

        // an album: the page sets album, album artist, track and cover ("" = none)
        let a = try XCTUnwrap(Downloads.request(fromPlaylistItem: [
            "url": "u", "title": "Pulse", "channel": "Kira Sol - Topic", "thumb": "t", "album": "Night",
            "albumArtist": "Kira Sol", "track": 3, "cover": ""]))
        XCTAssertEqual(a["artist"] as? String, "Kira Sol")
        XCTAssertEqual(a["album"] as? String, "Night")
        XCTAssertEqual(a["albumArtist"] as? String, "Kira Sol")
        XCTAssertEqual(a["track"] as? Int, 3)
        XCTAssertEqual(a["cover"] as? String, "")

        XCTAssertNil(Downloads.request(fromPlaylistItem: ["title": "no url"]))
    }

    func testInfoAddsGuessAndMatches() {
        var asked: [Any] = []
        let match: [String: Any] = ["title": "Me at the Zoo", "artist": "jawed", "score": 7.0]
        let o = Downloads.info([
            "url": "https://www.youtube.com/watch?v=jNQXAC9IVRw", "title": "Me at the zoo", "channel": "jawed",
            "duration": 19, "thumb": "https://i.ytimg.com/x.jpg", "site": "Youtube",
            "artist": NSNull(), "track": NSNull(), "album": NSNull()]) { a, t, d, max in
            asked = [a, t, d, max]
            return [match]
        }
        XCTAssertEqual(asked as? [AnyHashable], ["jawed", "Me at the zoo", 19, 4])
        XCTAssertEqual(o["url"] as? String, "https://www.youtube.com/watch?v=jNQXAC9IVRw")
        XCTAssertEqual(o["title"] as? String, "Me at the zoo")
        XCTAssertEqual(o["channel"] as? String, "jawed")
        XCTAssertEqual(o["duration"] as? Int, 19)
        XCTAssertEqual(o["thumb"] as? String, "https://i.ytimg.com/x.jpg")
        XCTAssertEqual(o["site"] as? String, "Youtube")
        let g = o["guess"] as? [String: String]
        XCTAssertEqual(g, ["artist": "jawed", "title": "Me at the zoo", "album": ""], "JSON null album: empty")
        XCTAssertEqual((o["matches"] as? [[String: Any]])?.first?["title"] as? String, "Me at the Zoo")

        // yt-dlp's music fields win over the video title
        let m = Downloads.info(["title": "Pulse (Official Video)", "channel": "Neon Hearts - Topic",
                                "artist": "Neon Hearts, Grauton", "track": "Pulse", "album": "Night"]) { _, _, _, _ in [] }
        XCTAssertEqual(m["guess"] as? [String: String], ["artist": "Neon Hearts", "title": "Pulse", "album": "Night"])
    }

    // ------------------------------------------------------------ jobs (DownloadService.java)

    func testJobLifecycle() throws {
        let jobs = DownloadJobs()
        let a = jobs.enqueue(["url": "u1", "title": "One", "artist": "A"])
        let b = jobs.enqueue(["url": "u2", "title": "Two", "artist": "B"])
        XCTAssertTrue(a.hasPrefix("dl") && a.hasSuffix("_1"))
        XCTAssertNotEqual(a, b)
        let list = jobs.list()
        XCTAssertEqual(list.map { $0["id"] as? String }, [a, b], "oldest first")
        XCTAssertEqual(list[0]["state"] as? String, "queued")
        XCTAssertEqual(list[0]["pct"] as? Int, 0)
        XCTAssertEqual(list[0]["title"] as? String, "One")
        XCTAssertNil(list[0]["req"], "the request stays inside")

        let (req, run) = try XCTUnwrap(jobs.begin(a))
        XCTAssertEqual(req["url"] as? String, "u1")
        XCTAssertNil(jobs.begin(a), "only queued jobs start")
        XCTAssertEqual(jobs.state(a), "downloading")
        XCTAssertTrue(jobs.progress(a, 40))
        XCTAssertFalse(jobs.progress(a, 40), "no change, no event")
        XCTAssertEqual(jobs.view(a)?["pct"] as? Int, 40)
        jobs.set(a, "converting", 100, "")
        XCTAssertFalse(jobs.progress(a, 50), "late progress does not undo the next step")
        XCTAssertFalse(jobs.retry(a), "running jobs are not retried")
        jobs.done(a, file: "A - One.mp3")
        let v = try XCTUnwrap(jobs.view(a))
        XCTAssertEqual(v["state"] as? String, "done")
        XCTAssertEqual(v["pct"] as? Int, 100)
        XCTAssertEqual(v["message"] as? String, "")
        XCTAssertEqual(v["file"] as? String, "A - One.mp3")
        XCTAssertNil(v["run"])
        XCTAssertFalse(run.isEmpty)
    }

    func testCancelAndRetry() throws {
        let jobs = DownloadJobs()
        let q = jobs.enqueue(["url": "u", "title": "Waiting"])
        XCTAssertNil(jobs.cancel(q), "nothing runs yet")
        XCTAssertEqual(jobs.state(q), "cancelled", "a queued job is cancelled at once")
        XCTAssertNil(jobs.begin(q), "and never starts")

        let r = jobs.enqueue(["url": "u", "title": "Running"])
        let first = try XCTUnwrap(jobs.begin(r)).run
        XCTAssertEqual(jobs.cancel(r), first, "a running job: mp3dl must stop this attempt")
        XCTAssertTrue(jobs.isCancelled(r))
        jobs.set(r, "cancelled", 0, "")

        XCTAssertTrue(jobs.retry(r))
        XCTAssertFalse(jobs.isCancelled(r), "a retry forgets the cancel")
        XCTAssertEqual(jobs.state(r), "queued")
        let second = try XCTUnwrap(jobs.begin(r)).run
        XCTAssertNotEqual(first, second, "each attempt has its own key")

        jobs.set(r, "error", 0, "This video is unavailable")
        XCTAssertEqual(jobs.view(r)?["message"] as? String, "This video is unavailable")
        XCTAssertTrue(jobs.retry(r))
        XCTAssertEqual(jobs.view(r)?["message"] as? String, "")
        XCTAssertFalse(jobs.retry("nope"))
        XCTAssertNil(jobs.cancel("nope"))
    }
}
