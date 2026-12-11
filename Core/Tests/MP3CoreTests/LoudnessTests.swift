// Port of LoudnessTest.java, plus tests of measuring through a Decoder, the cache file and writing ReplayGain
// (iOS only: on Android those need MediaCodec and a device).
import XCTest
@testable import MP3Core

final class LoudnessTests: XCTestCase {

    /// seconds of a sine at hz with peak amplitude dBFS, the same in every channel.
    private static func sine(_ rate: Int, _ channels: Int, _ hz: Double, _ dbfs: Double, _ seconds: Double) -> [Float] {
        let frames = Int(Double(rate) * seconds)
        var out = [Float](repeating: 0, count: frames * channels)
        let a = pow(10, dbfs / 20)
        for i in 0..<frames {
            let v = Float(a * sin(2 * Double.pi * hz * Double(i) / Double(rate)))
            for c in 0..<channels { out[i * channels + c] = v }
        }
        return out
    }

    private static func measure(_ rate: Int, _ channels: Int, _ parts: [Float]...) -> Double {
        let m = Loudness.Meter(rate, channels)
        for p in parts { m.add(p, p.count / channels) }
        return m.integrated()
    }

    func testMatchesTheBs1770ReferenceTone() {
        // EBU Tech 3341: a 997 Hz sine at -20 dBFS in one channel reads -23.0 LUFS (+3 dB with two channels)
        XCTAssertEqual(-23.0, Self.measure(48000, 1, Self.sine(48000, 1, 997, -20, 5)), accuracy: 0.1)
        XCTAssertEqual(-20.0, Self.measure(48000, 2, Self.sine(48000, 2, 997, -20, 5)), accuracy: 0.1)
        XCTAssertEqual(-20.0, Self.measure(44100, 2, Self.sine(44100, 2, 997, -20, 5)), accuracy: 0.1,
                       "44.1 kHz (most MP3s) too")
        XCTAssertEqual(-30.0, Self.measure(44100, 2, Self.sine(44100, 2, 997, -30, 5)), accuracy: 0.1)
    }

    func testKWeightingCutsBassAndLiftsTreble() {
        let low = Self.measure(44100, 2, Self.sine(44100, 2, 30, -20, 5))
        let high = Self.measure(44100, 2, Self.sine(44100, 2, 8000, -20, 5))
        XCTAssertTrue(low < -22, "30 Hz counts less: \(low)")
        XCTAssertTrue(high > -17, "8 kHz counts more: \(high)")
    }

    func testSilenceAndQuietPartsAreGatedOut() {
        let silence = [Float](repeating: 0, count: 44100 * 2 * 5)
        XCTAssertTrue(Self.measure(44100, 2, silence).isNaN)
        XCTAssertTrue(Self.measure(44100, 2, Self.sine(44100, 2, 997, -20, 0.3)).isNaN, "less than one block")
        // a tone with long silence and a very quiet passage: the gates ignore both
        let gated = Self.measure(44100, 2, Self.sine(44100, 2, 997, -20, 5), silence, Self.sine(44100, 2, 997, -60, 5))
        XCTAssertEqual(-20.0, gated, accuracy: 0.2)
    }

    func testGainsPreferTagsThenMeasurementsAndNeverBoost() {
        let nan = Double.nan
        XCTAssertEqual(-6.0, Loudness.gainDb("track", nan, nan, -12, nan, -7), accuracy: 1e-9)
        XCTAssertEqual(-3.5, Loudness.gainDb("track", -3.5, nan, -12, nan, -7), accuracy: 1e-9, "ReplayGain tag wins")
        XCTAssertEqual(-2.0, Loudness.gainDb("album", -3.5, -2.0, -12, -9, -7), accuracy: 1e-9, "album mode")
        XCTAssertEqual(-9.0, Loudness.gainDb("album", nan, nan, -12, -9, -7), accuracy: 1e-9, "album from measurements")
        XCTAssertEqual(-6.0, Loudness.gainDb("album", nan, nan, -12, nan, -7), accuracy: 1e-9, "album unknown: the song's")
        XCTAssertEqual(-7.0, Loudness.gainDb("track", nan, nan, nan, nan, -7), accuracy: 1e-9, "unknown song")
        XCTAssertEqual(0.0, Loudness.gainDb("track", nan, nan, -25, nan, -7), accuracy: 1e-9, "quiet songs are not boosted")
        XCTAssertEqual(-20.0, Loudness.gainDb("track", nan, nan, 5, nan, -7), accuracy: 1e-9, "limited cut")
        XCTAssertEqual(0.5, Loudness.factor(-6.0206), accuracy: 1e-4)
    }

    func testAlbumLoudnessIsAnEnergyAverage() {
        XCTAssertEqual(-10.0, Loudness.albumLufs([-10.0, -10.0, nil, Double.nan]), accuracy: 1e-9)
        // -10 and -20 LUFS: the loud song dominates
        XCTAssertEqual(-12.596, Loudness.albumLufs([-10.0, -20.0]), accuracy: 1e-3)
        XCTAssertTrue(Loudness.albumLufs([nil]).isNaN)
    }

    private static func track(_ id: String, _ album: String, _ rg: Double) -> Library.Track {
        var t = Library.Track(URL(fileURLWithPath: id))
        t.album = album
        t.rgTrack = rg
        return t
    }

    private static func get(_ w: [(id: String, track: Double, album: Double)], _ id: String) -> [Double] {
        guard let e = w.first(where: { $0.id == id }) else { return [] }
        return [e.track, e.album]
    }

    func testReplayGainToWriteForMeasuredSongsOnly() {
        let nan = Double.nan
        let l = [
            Self.track("a1", "A", nan), Self.track("a2", "A", nan),     // album A: both measured
            Self.track("b1", "B", nan), Self.track("b2", "B", nan),     // album B: b2 unknown
            Self.track("c1", "C", -4.0), Self.track("c2", "C", nan),    // c1 has a tag already
            Self.track("s", "", nan)]
        let m: [String: Double] = ["a1": -10.0, "a2": -14.0, "b1": -9.0, "b2": nan, "c1": -12.0, "c2": -16.0, "s": -20.5]
        let w = Loudness.tagsToWrite(l, m)
        XCTAssertEqual(["a1", "a2", "b1", "c2", "s"], w.map { $0.id })
        XCTAssertEqual(-8.0, Self.get(w, "a1")[0], accuracy: 1e-9)
        let albumA = -18 - Loudness.albumLufs([-10.0, -14.0])
        XCTAssertEqual(Double(AudioFx.javaRound(albumA * 100)) / 100.0, Self.get(w, "a1")[1], accuracy: 1e-9)
        XCTAssertEqual(Self.get(w, "a1")[1], Self.get(w, "a2")[1], accuracy: 1e-9)
        XCTAssertEqual(true, Self.get(w, "b1")[1].isNaN, "album not complete")
        let albumC = -18 - Loudness.albumLufs([-14.0, -16.0])       // c1 from its tag: -18 - -4
        XCTAssertEqual(Double(AudioFx.javaRound(albumC * 100)) / 100.0, Self.get(w, "c2")[1], accuracy: 1e-9)
        XCTAssertEqual(2.5, Self.get(w, "s")[0], accuracy: 1e-9)
        XCTAssertEqual(true, Self.get(w, "s")[1].isNaN, "no album")
    }

    // ------------------------------------------------------------ iOS only: measuring, cache, tags

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LoudnessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// An MP3 file with an ID3 tag (album) and a few silent CBR frames.
    private func song(_ lib: Library, _ name: String, _ album: String) throws {
        var g = Id3.Tags()
        g.title = name
        g.album = album
        var audio: [UInt8] = []
        for _ in 0..<20 {
            var f = [UInt8](repeating: 0, count: 417)
            f[0] = 0xFF
            f[1] = 0xFB
            f[2] = 0x90
            audio += f
        }
        try Data(Id3.build(g) + audio).write(to: lib.musicDir().appendingPathComponent(name))
    }

    /// A decoder that plays a 997 Hz stereo tone at the level given per file name (in buffers of 4096 frames);
    /// files not in the map cannot be decoded.
    private static func toneDecoder(_ levels: [String: Double], calls: Counter? = nil) -> Loudness.Decoder {
        return { file, format, samples in
            calls?.n += 1
            guard let db = levels[file.lastPathComponent] else { throw Id3.IOError("not audio") }
            format(44100, 2)
            let s = sine(44100, 2, 997, db, 3)
            try s.withUnsafeBufferPointer { all in
                var f = 0
                while f < s.count / 2 {
                    let n = min(4096, s.count / 2 - f)
                    let part = UnsafeBufferPointer(rebasing: all[(f * 2)..<((f + n) * 2)])
                    if !samples(part, n) { throw Id3.IOError("stopped") }
                    f += n
                }
            }
        }
    }

    final class Counter {
        var n = 0
    }

    func testMeasuresThroughTheDecoder() {
        let f = URL(fileURLWithPath: "/x/loud.mp3")
        XCTAssertEqual(-20.0, Loudness.measure(f, Loudness.Cancel(), Self.toneDecoder(["loud.mp3": -20])), accuracy: 0.1)
        XCTAssertTrue(Loudness.measure(f, Loudness.Cancel(), Self.toneDecoder([:])).isNaN, "cannot decode")
        XCTAssertTrue(Loudness.measure(f, Loudness.Cancel(true), Self.toneDecoder(["loud.mp3": -20])).isNaN, "cancelled")
        XCTAssertTrue(Loudness.measure(f, Loudness.Cancel(), { _, _, _ in }).isNaN, "no format, no samples")
    }

    func testMeasuresTheLibraryOnceAndKeepsTheAndroidCacheFile() throws {
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: root)
        try song(lib, "a.mp3", "A")
        try song(lib, "b.mp3", "A")
        try song(lib, "broken.mp3", "")
        let calls = Counter()
        let decoder = Self.toneDecoder(["a.mp3": -20, "b.mp3": -30], calls: calls)
        let loud = Loudness(stateDir: root, library: lib, decoder: decoder)
        XCTAssertEqual(0, Library.optInt(loud.status(), "measured", -1))
        XCTAssertEqual(-7.0, loud.fallbackDb(), "nothing measured yet")

        XCTAssertEqual(3, loud.measureAll(Loudness.Cancel(), nil))
        XCTAssertEqual(3, calls.n)
        XCTAssertEqual(0, loud.measureAll(Loudness.Cancel(), nil), "all known now")
        XCTAssertEqual(3, calls.n)
        let a = try XCTUnwrap(lib.find("a.mp3")), broken = try XCTUnwrap(lib.find("broken.mp3"))
        XCTAssertEqual(-20.0, loud.cached(a), accuracy: 0.1)
        XCTAssertTrue(loud.known(broken), "an undecodable song is not tried again")
        XCTAssertTrue(loud.cached(broken).isNaN)
        let st = loud.status()
        XCTAssertEqual(3, Library.optInt(st, "measured", -1))
        XCTAssertEqual(3, Library.optInt(st, "total", -1))
        XCTAssertEqual(2, Library.optInt(st, "unsaved", -1))

        // the cache file: {file: {s, m, l}}, l rounded to 0.01 and absent for undecodable songs
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("loudness.json")))
            as? [String: Any])
        let ea = try XCTUnwrap(o["a.mp3"] as? [String: Any]), eb = try XCTUnwrap(o["broken.mp3"] as? [String: Any])
        XCTAssertEqual(a.size, Library.optLong(ea, "s", -1))
        XCTAssertEqual(a.modified, Library.optLong(ea, "m", -1))
        let l = Library.optDouble(ea, "l", .nan)
        XCTAssertEqual(l, (l * 100).rounded() / 100, accuracy: 1e-9)
        XCTAssertNil(eb["l"])

        // a fresh instance reads the file
        let again = Loudness(stateDir: root, library: lib, decoder: decoder)
        XCTAssertEqual(loud.cached(a), again.cached(a), accuracy: 0.005, "rounded to 0.01 in the file")
        XCTAssertEqual(0, again.measureAll(Loudness.Cancel(), nil))

        // album mode: the energy average of the album's songs, never louder than the file
        let album = lib.albumOf(a)
        XCTAssertEqual(Loudness.factor(Loudness.gainDb("album", .nan, .nan, loud.cached(a),
                                                       Loudness.albumLufs([loud.cached(a), loud.cached(lib.find("b.mp3")!)]),
                                                       -7)),
                       loud.factorFor(a, album, "album"), accuracy: 1e-6)
        XCTAssertEqual(1, loud.factorFor(a, album, "track"), accuracy: 1e-6, "-20 LUFS is quieter than the target")
    }

    func testCancelledMeasurementsAreNotRemembered() throws {
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: root)
        try song(lib, "a.mp3", "A")
        let cancel = Loudness.Cancel()
        let loud = Loudness(stateDir: root, library: lib, decoder: { file, format, samples in
            format(44100, 2)
            cancel.set(true)                                     // the user stops while the song is decoded
            let s = Self.sine(44100, 2, 997, -20, 1)
            _ = s.withUnsafeBufferPointer { samples($0, s.count / 2) }
        })
        let a = try XCTUnwrap(lib.find("a.mp3"))
        XCTAssertTrue(loud.ensure(a, cancel).isNaN)
        XCTAssertFalse(loud.known(a))
    }

    func testWritesReplayGainIntoTheFiles() throws {
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: root)
        try song(lib, "a.mp3", "A")
        try song(lib, "b.mp3", "A")
        let loud = Loudness(stateDir: root, library: lib, decoder: Self.toneDecoder(["a.mp3": -20, "b.mp3": -30]))
        loud.measureAll(Loudness.Cancel(), nil)
        let la = loud.cached(lib.find("a.mp3")!), lb = loud.cached(lib.find("b.mp3")!)
        XCTAssertEqual(2, loud.tagsToWriteCount())
        var seen: [Int] = []
        XCTAssertEqual(2, loud.writeTags(Loudness.Cancel(), { done, total, _ in
            XCTAssertEqual(2, total)
            seen.append(done)
        }))
        XCTAssertEqual([1, 2], seen)
        let a = try XCTUnwrap(lib.find("a.mp3")), b = try XCTUnwrap(lib.find("b.mp3"))
        XCTAssertEqual(Double(AudioFx.javaRound((-18 - la) * 100)) / 100, a.rgTrack, accuracy: 1e-9)
        XCTAssertEqual(Double(AudioFx.javaRound((-18 - lb) * 100)) / 100, b.rgTrack, accuracy: 1e-9)
        let album = Double(AudioFx.javaRound((-18 - Loudness.albumLufs([la, lb])) * 100)) / 100
        XCTAssertEqual(album, a.rgAlbum, accuracy: 1e-9)
        XCTAssertEqual(album, b.rgAlbum, accuracy: 1e-9)
        XCTAssertEqual(0, loud.tagsToWriteCount(), "tagged songs need nothing more")
        XCTAssertTrue(loud.known(a), "known from the tag, though the file changed")
    }
}
