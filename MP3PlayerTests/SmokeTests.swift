// The app with real songs in the simulator: the iOS twin of the Android emulator smoke test (device-smoke.mjs).
// It runs inside the app, puts the sample MP3s (tools/make-test-mp3s.py in the Android repo) into its Music folder
// and drives the page in the app's own web view, as a user would through the bridge: library, play and skip,
// crossfade, A–B repeat, sleep timer, favourites, loudness, no crash. Screenshots of the main screens at the end.
// Only when CI passes the folders (otherwise skipped):
//   TEST_RUNNER_SMOKE_MP3S=<folder of MP3s> TEST_RUNNER_SMOKE_OUT=<folder for screenshots> xcodebuild test …
import XCTest
import WebKit
@testable import MP3Player

@MainActor
final class SmokeTests: XCTestCase {
    private var web: WKWebView { AppModel.shared.page.web }

    /// Runs `return <expr>` in the page (promises are awaited).
    @discardableResult
    private func js(_ body: String) async throws -> Any? {
        try await web.callAsyncJavaScript(body, contentWorld: .page)
    }

    private func until(_ what: String, _ expr: String, timeout: TimeInterval = 15) async throws {
        let end = Date().addingTimeInterval(timeout)
        var last: Any?
        while Date() < end {
            last = try? await js("return (\(expr))")
            if last as? Bool == true { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTFail("timed out: \(what) (last: \(String(describing: last)))")
        throw CancellationError()
    }

    /// A string as a JavaScript literal.
    private func lit(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        return String(String(data: data, encoding: .utf8)!.dropFirst().dropLast())
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    private func screenshot(_ name: String, to dir: URL?) async throws {
        guard let dir else { return }
        try await pause(0.6)                                       // the page's transitions
        let image = try await web.takeSnapshot(configuration: nil)
        try image.pngData()?.write(to: dir.appendingPathComponent(name + ".png"))
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testTheAppWithSampleSongs() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["SMOKE_MP3S"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("SMOKE_MP3S not set (CI's smoke step sets it)")
        }
        let out = env["SMOKE_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }

        // the sample songs into the app's Music folder, then the page reads the library again
        let fm = FileManager.default
        let mp3s = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).filter { $0.pathExtension == "mp3" }
        XCTAssertGreaterThan(mp3s.count, 5, "sample MP3s in \(source.path)")
        try fm.createDirectory(at: Store.music, withIntermediateDirectories: true)
        for f in mp3s {
            let to = Store.music.appendingPathComponent(f.lastPathComponent)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: f, to: to)
        }
        try await until("the page is up", "typeof libLoaded !== 'undefined'", timeout: 30)
        try await js("loadLibrary(); return true")
        try await until("songs in the library", "tracks.length === \(mp3s.count)", timeout: 60)
        let titles = try await js("return tracks.filter(t => t.title).length") as? Int ?? 0
        XCTAssertGreaterThan(titles, mp3s.count / 2, "tags read")
        try await screenshot("1-songs", to: out)

        let ids = try await js("return tracks.slice().sort((a,b)=>a.id.localeCompare(b.id)).slice(0,4).map(t=>t.id)") as? [String] ?? []
        XCTAssertEqual(ids.count, 4)
        let idsJson = String(data: try JSONSerialization.data(withJSONObject: ids), encoding: .utf8)!
        let q = { (i: Int) in "cur && cur.id === \(self.lit(ids[i]))" }

        // play and skip
        try await js("native.setShuffle(false); native.setRepeat('off'); native.playQueue(\(lit(idsJson)), 0); return true")
        try await until("first song playing", "playing && \(q(0))")
        try await until("position moves", "pos > 500", timeout: 8)
        try await js("native.next(); return true")
        try await until("second song after next", "\(q(1)) && playing")
        try await js("native.prev(); return true")
        try await until("first song after previous", q(0))

        // the now playing screen, for the README
        try await js("$('mini').click(); return true")
        try await until("now playing open", "$('np').classList.contains('open')")
        try await screenshot("2-now-playing", to: out)
        try await js("window.__back(); return true")
        try await pause(0.5)

        // crossfade hands over to the next song
        let sound = try await js("return JSON.stringify(JSON.parse(await native.getSound()).settings)") as? String ?? "{}"
        try await js("const s = JSON.parse(await native.getSound()).settings; s.crossfade = 2; await native.setSound(JSON.stringify(s)); return true")
        try await js("native.playQueue(\(lit(idsJson)), 0); return true")
        try await until("playing", "playing && \(q(0)) && dur > 0")
        try await js("await native.seekTo(dur - 4000); return true")
        try await until("next song after the fade", "\(q(1)) && playing")
        try await pause(1.5)
        try await until("still the next song and playing", "\(q(1)) && playing && pos > 0")
        try await js("await native.setSound(\(lit(sound))); return true")

        // A–B repeat loops
        try await js("native.playQueue(\(lit(idsJson)), 0); return true")
        try await until("playing", "playing && dur > 6000")
        try await js("await native.setAB(1000, 3000); return true")
        try await until("loop reported", "ab && ab.a === 1000 && ab.b === 3000")
        try await pause(4.5)
        try await until("inside the loop", "pos >= 900 && pos <= 3600", timeout: 3)
        try await js("await native.setAB(-1, -1); return true")
        try await until("loop off", "!ab")

        // sleep timer on and off
        try await js("await native.setSleepTimer(1); return true")
        try await until("timer set", "sleepAt > Date.now()")
        try await js("await native.setSleepTimer(0); return true")
        try await until("timer off", "sleepAt === 0 && !sleepSong")

        // favourite toggles
        let first = lit(ids[0])
        let was = try await js("return favs.has(\(first))") as? Bool ?? false
        try await js("await native.setFavourite(\(first), \(!was)); await loadFavs(); return true")
        try await until("stored", "favs.has(\(first)) === \(!was)")
        try await js("await native.setFavourite(\(first), \(was)); await loadFavs(); return true")

        // the other screens, for the README
        for (i, tab) in ["albums", "artists"].enumerated() {
            try await js("document.querySelector('#nav button[data-tab=\"\(tab)\"]').click(); return true")
            try await screenshot("\(i + 3)-\(tab)", to: out)
        }
        try await js("document.querySelector('#nav button[data-tab=\"songs\"]').click(); return true")

        // loudness of the songs is measured
        try await js("""
            window.__smokeLoud = null; const o = window.__loud;
            window.__loud = e => { if (e.type === 'done') window.__smokeLoud = e; if (o) o(e); };
            native.measureLoudness(); return true
            """)
        try await until("measuring done", "window.__smokeLoud !== null", timeout: 180)
        let measured = try await js("return JSON.parse(await native.loudnessStatus()).measured") as? Int ?? 0
        XCTAssertGreaterThan(measured, 0, "songs measured")

        // no crash
        let crashed = try await js("return await native.newCrash()") as? Bool ?? false
        XCTAssertFalse(crashed, "the app noted a crash")
        try await js("if (playing) native.togglePlay(); return true")
    }
}
