// Port of ScrobblerTest.java, plus tests of the queue, the stored accounts and the requests (network stubbed).
import XCTest
@testable import MP3Core
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ScrobblerTests: XCTestCase {

    private var dir: URL!
    private var secrets: MemorySecrets!
    private var s: Scrobbler!
    /// The requests the stub saw.
    private var sent: [URLRequest] = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ScrobblerTests-\(UUID().uuidString)")
        secrets = MemorySecrets()
        s = Scrobbler(dir, secrets: secrets)
        sent = []
    }

    override func tearDownWithError() throws {
        Net.transport = nil
        Net.offline = false
        try? FileManager.default.removeItem(at: dir)
    }

    private func stub(_ answer: @escaping (URLRequest) -> (Int, String)) {
        Net.transport = { [unowned self] r in
            sent.append(r)
            let (status, body) = answer(r)
            return Net.Response(status: status, body: Data(body.utf8))
        }
    }

    private func object(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    private func body(_ r: URLRequest) -> String {
        String(decoding: r.httpBody ?? Data(), as: UTF8.self)
    }

    private func fileText() -> String {
        (try? String(contentsOf: s.file, encoding: .utf8)) ?? ""
    }

    // ------------------------------------------------------------ ScrobblerTest.java

    func testASongCountsAfterHalfOfItOrFourMinutes() {
        XCTAssertFalse(Scrobbler.counts(200_000, 99_000))
        XCTAssertTrue(Scrobbler.counts(200_000, 100_000))
        XCTAssertTrue(Scrobbler.counts(20 * 60_000, 240_000), "long songs: 4 minutes")
        XCTAssertFalse(Scrobbler.counts(20 * 60_000, 239_000))
        XCTAssertFalse(Scrobbler.counts(30_000, 30_000), "30 s or less never")
        XCTAssertTrue(Scrobbler.counts(0, 240_000), "unknown length: 4 minutes")
    }

    func testLastfmSignatureIsTheMd5OfTheSortedParameters() {
        let p = ["username": "mira", "password": "pässword", "method": "auth.getMobileSession", "api_key": "k123",
                 "format": "json"]                                   // format is never part of the signature
        XCTAssertEqual("2f1be532a0bdcd06b909b462e3f18725", Scrobbler.lfmSignature(p, "s456"))
    }

    func testLastfmBatchesUseIndexedParametersAndTheMainArtist() {
        let l = [Scrobbler.Listen("Neon Hearts", "Pulse", "Afterglow", "", 0, 200_400, 1764600000),
                 Scrobbler.Listen("Kira Sol feat. Grauton", "Summer Static", "", "", 0, 0, 1764600300)]
        let p = Scrobbler.lfmScrobbleParams(l, "k", "sec", "S")
        XCTAssertEqual("Kira Sol", p["artist[1]"])
        XCTAssertEqual("200", p["duration[0]"])
        XCTAssertEqual("1764600300", p["timestamp[1]"])
        XCTAssertNil(p["album[1]"], "no empty album")
        XCTAssertEqual("json", p["format"])
        XCTAssertEqual("49cb46ebd52958a0ed45247d7458e02a", p["api_sig"])
    }

    func testListenBrainzBodies() throws {
        let l = Scrobbler.Listen("Kira Sol feat. Grauton", "Summer Static", "Road Trip Mix", "Various Artists", 1, 201_000, 1764600000)
        // through JSON text and back, as it is sent
        let single = object(Library.jsonText(Scrobbler.lbBody("single", [l], "2.4"))!)
        XCTAssertEqual("single", single["listen_type"] as? String)
        let item = try XCTUnwrap((single["payload"] as? [Any])?.first as? [String: Any])
        XCTAssertEqual(1764600000, (item["listened_at"] as? NSNumber)?.intValue)
        let meta = try XCTUnwrap(item["track_metadata"] as? [String: Any])
        XCTAssertEqual("Kira Sol feat. Grauton", meta["artist_name"] as? String)
        XCTAssertEqual("Road Trip Mix", meta["release_name"] as? String)
        let info = try XCTUnwrap(meta["additional_info"] as? [String: Any])
        XCTAssertEqual(201_000, (info["duration_ms"] as? NSNumber)?.intValue)
        XCTAssertEqual(1, (info["tracknumber"] as? NSNumber)?.intValue)
        XCTAssertEqual(["Kira Sol", "Grauton"], info["artist_names"] as? [String])
        XCTAssertEqual("2.4", info["submission_client_version"] as? String)
        let now = Scrobbler.lbBody("playing_now", [l], "2.4")
        let nowItem = try XCTUnwrap((now["payload"] as? [Any])?.first as? [String: Any])
        XCTAssertNil(nowItem["listened_at"], "playing now has no time")
    }

    func testListensSurviveTheQueueAndItStaysBounded() {
        let l = Scrobbler.Listen("A", "T", "Al", "AA", 3, 1000, 42)
        let back = Scrobbler.Listen.of(object(Library.jsonText(l.json())!))
        XCTAssertEqual("A", back.artist)
        XCTAssertEqual("AA", back.albumArtist)
        XCTAssertEqual(3, back.trackNo)
        XCTAssertEqual(42, back.startedAt)
        let q: [Any] = Array(0..<(Scrobbler.MAX_QUEUE + 5))
        let t = Scrobbler.trim(q)
        XCTAssertEqual(Scrobbler.MAX_QUEUE, t.count)
        XCTAssertEqual(5, t[0] as? Int, "the oldest go first")
        XCTAssertTrue(Scrobbler.lfmAuthError(9))
        XCTAssertFalse(Scrobbler.lfmAuthError(29), "rate limit: try later")
    }

    // ------------------------------------------------------------ queue, accounts, requests

    func testFormEncodingLikeUrlEncoder() {
        XCTAssertEqual("a+b%C3%A4%26%3D*-._%7E", Scrobbler.urlEncode("a bä&=*-._~"))
        XCTAssertEqual("api_key=k&artist%5B0%5D=A+B&method=m", Scrobbler.form(["method": "m", "artist[0]": "A B", "api_key": "k"]))
    }

    func testListenBrainzTokenGoesToTheSecretsAndListensAreSent() throws {
        stub { r in
            XCTAssertEqual("Token tok", r.value(forHTTPHeaderField: "Authorization"))
            if r.url!.absoluteString.hasSuffix("validate-token") { return (200, "{\"valid\":true,\"user_name\":\"mira\"}") }
            return (200, "{\"status\":\"ok\"}")
        }
        XCTAssertFalse(s.any())
        XCTAssertEqual("mira", try s.connectListenBrainz("  tok \n"))
        XCTAssertTrue(s.connected(Scrobbler.LB))
        XCTAssertFalse(s.connected(Scrobbler.LFM))
        XCTAssertEqual("tok", s.lbToken())
        XCTAssertEqual("mira", s.lbUser())

        s.add(Scrobbler.Listen("Neon Hearts", "Pulse", "", "", 0, 200_000, 1764600000))
        var j = object(s.json())
        XCTAssertEqual(1, ((j["lb"] as? [String: Any])?["waiting"] as? NSNumber)?.intValue)
        XCTAssertEqual("mira", (j["lb"] as? [String: Any])?["user"] as? String)
        XCTAssertEqual(0, ((j["lfm"] as? [String: Any])?["waiting"] as? NSNumber)?.intValue, "not connected: no queue")
        XCTAssertTrue(fileText().contains("q_lb"))
        XCTAssertFalse(fileText().contains("tok"), "the token is not in the file")
        XCTAssertFalse(s.json().contains("tok"))

        s.add(Scrobbler.Listen("Kira Sol", "Summer Static", "", "", 0, 180_000, 1764600300))
        sent = []
        XCTAssertTrue(s.flush("1.0"))
        XCTAssertEqual(1, sent.count, "two listens in one import")
        XCTAssertEqual("POST", sent[0].httpMethod)
        XCTAssertEqual(Scrobbler.LB_API + "submit-listens", sent[0].url?.absoluteString)
        XCTAssertEqual("application/json", sent[0].value(forHTTPHeaderField: "Content-Type"))
        let b = object(body(sent[0]))
        XCTAssertEqual("import", b["listen_type"] as? String)
        XCTAssertEqual(2, (b["payload"] as? [Any])?.count)
        j = object(s.json())
        XCTAssertEqual(0, ((j["lb"] as? [String: Any])?["waiting"] as? NSNumber)?.intValue)
        XCTAssertEqual("", (j["last"] as? [String: Any])?["error"] as? String)
        XCTAssertNotNil((j["last"] as? [String: Any])?["time"])

        s.disconnect(Scrobbler.LB)
        XCTAssertFalse(s.any())
        XCTAssertNil(secrets.get(Scrobbler.LB))
    }

    func testABadTokenIsNotKept() {
        stub { _ in (401, "{\"code\":401,\"message\":\"Invalid authorization token.\",\"valid\":false}") }
        XCTAssertThrowsError(try s.connectListenBrainz("bad")) { e in
            XCTAssertEqual("ListenBrainz did not accept this token", e.localizedDescription)
        }
        XCTAssertFalse(s.connected(Scrobbler.LB))
    }

    func testListensWaitWhileOfflineAndARevokedTokenDisconnects() throws {
        stub { _ in (200, "{\"valid\":true,\"user_name\":\"mira\"}") }
        _ = try s.connectListenBrainz("tok")
        s.add(Scrobbler.Listen("A", "T", "", "", 0, 0, 1))
        Net.offline = true
        XCTAssertFalse(s.flush("1.0"))
        XCTAssertEqual(1, s.queue(Scrobbler.LB).count, "kept for later")
        XCTAssertEqual(1, s.waiting())
        XCTAssertTrue(s.json().contains("Offline mode is on"))
        Net.offline = false
        stub { _ in (500, "") }
        XCTAssertFalse(s.flush("1.0"))
        XCTAssertTrue(s.json().contains("ListenBrainz HTTP 500"))
        XCTAssertEqual(1, s.queue(Scrobbler.LB).count)
        stub { _ in (401, "") }
        XCTAssertTrue(s.flush("1.0"), "nothing left to send")
        XCTAssertFalse(s.connected(Scrobbler.LB))
        XCTAssertEqual(0, s.queue(Scrobbler.LB).count)
        XCTAssertTrue(s.json().contains("connect again"))
    }

    func testLastfmLoginKeepsTheSessionKeyNotThePassword() throws {
        stub { _ in (200, "{\"session\":{\"name\":\"Mira\",\"key\":\"SK1\",\"subscriber\":0}}") }
        XCTAssertEqual("Mira", try s.connectLastfm(" k123 ", "s456", "mira", "pässword"))
        let form = body(sent[0])
        XCTAssertEqual("application/x-www-form-urlencoded", sent[0].value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(form.contains("api_sig=2f1be532a0bdcd06b909b462e3f18725"), form)
        XCTAssertTrue(form.contains("password=p%C3%A4ssword"))
        let stored = try XCTUnwrap(secrets.get(Scrobbler.LFM))
        XCTAssertFalse(stored.contains("pässword"), "the password is not kept")
        XCTAssertTrue(stored.contains("SK1"))
        XCTAssertTrue(s.connected(Scrobbler.LFM))
        XCTAssertEqual("Mira", (object(s.json())["lfm"] as? [String: Any])?["user"] as? String)

        // now playing: signed, with the main artist
        sent = []
        s.nowPlaying(Scrobbler.Listen("Kira Sol feat. Grauton", "Summer Static", "", "", 0, 0, 1), "1.0")
        XCTAssertEqual(1, sent.count)
        XCTAssertTrue(body(sent[0]).contains("method=track.updateNowPlaying"))
        XCTAssertTrue(body(sent[0]).contains("artist=Kira+Sol&"))

        s.add(Scrobbler.Listen("A", "T", "", "", 0, 0, 1))
        stub { _ in (200, "{\"error\":29,\"message\":\"Rate limit exceeded\"}") }
        XCTAssertFalse(s.flush("1.0"), "try later")
        XCTAssertTrue(s.connected(Scrobbler.LFM))
        XCTAssertEqual(1, s.queue(Scrobbler.LFM).count)
        XCTAssertTrue(s.json().contains("Last.fm: Rate limit exceeded"))
        stub { _ in (200, "{\"error\":9,\"message\":\"Invalid session key\"}") }
        XCTAssertTrue(s.flush("1.0"))
        XCTAssertFalse(s.connected(Scrobbler.LFM))
        XCTAssertTrue(s.json().contains("Last.fm: Invalid session key – connect again"))
    }

    func testLastfmLoginErrorsComeFromLastfm() {
        stub { _ in (403, "{\"error\":4,\"message\":\"Authentication Failed - You do not have permissions to access the service\"}") }
        XCTAssertThrowsError(try s.connectLastfm("k", "s", "mira", "wrong")) { e in
            XCTAssertTrue(e.localizedDescription.hasPrefix("Authentication Failed"))
        }
        stub { _ in (502, "") }
        XCTAssertThrowsError(try s.connectLastfm("k", "s", "mira", "pw")) { e in
            XCTAssertEqual("Last.fm did not accept the login (HTTP 502)", e.localizedDescription)
        }
        XCTAssertFalse(s.connected(Scrobbler.LFM))
    }
}
