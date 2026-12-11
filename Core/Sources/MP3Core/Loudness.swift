// Port of Loudness.java.
// Volume normalisation: how loud each song is (integrated loudness after ITU-R BS.1770 / EBU R128, in LUFS),
// measured once by decoding the file and cached in loudness.json, and the volume factor that brings a song (or its
// album) to a common level. ReplayGain tags in the file are used instead of a measurement when present. The player
// can only turn songs down, so the target is the ReplayGain 2 reference level, -18 LUFS.
// Android's statics on a Context become an instance on the state folder and the library (the app creates one).
// Decoding is the platform's job: Android used MediaCodec, here the app passes a `Decoder` (AVAudioFile on iOS) that
// feeds float samples to the meter. The cache file is the one Android writes: `<stateDir>/loudness.json`,
// {file name: {s: size, m: modified (ms), l: LUFS rounded to 0.01, absent when the song cannot be decoded}}.
import Foundation

public final class Loudness: @unchecked Sendable {

    public static let TARGET_LUFS = -18.0
    public static let MAX_CUT_DB = -20.0
    /// Gain for a song that has not been measured yet, when nothing is known about the library either.
    public static let DEFAULT_GAIN_DB = -7.0
    /// The cache file's name (in the state folder, like Android's files folder).
    public static let CACHE = "loudness.json"

    /// Decodes a file for measuring. Calls `format` with the sample rate and channel count before the first samples
    /// (again when they change: the measurement then starts over, as on Android), then `samples` for each decoded
    /// buffer with `frames` frames of interleaved Float samples (-1..1, `frames * channels` values). `samples`
    /// returns false when the measurement was cancelled: stop decoding then and return. Throw (or never call
    /// `format`) when the file cannot be decoded.
    public typealias Decoder = (_ file: URL,
                                _ format: (_ sampleRate: Int, _ channels: Int) -> Void,
                                _ samples: (_ interleaved: UnsafeBufferPointer<Float>, _ frames: Int) -> Bool) throws -> Void

    /// Reports progress of measureAll / writeTags: songs done, songs to do, the current song (title or file name).
    public typealias Progress = (_ done: Int, _ total: Int, _ name: String) -> Void

    /// A thread-safe flag that stops a measurement (Java's AtomicBoolean).
    public final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool

        public init(_ value: Bool = false) {
            self.value = value
        }

        public func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        public func set(_ v: Bool) {
            lock.lock()
            value = v
            lock.unlock()
        }
    }

    private let library: Library
    private let decoder: Decoder
    public let cacheFile: URL
    /// `synchronized` (static) in Java: guards the cache. Measuring runs outside it.
    private let lock = NSRecursiveLock()
    /// file → {size, modified, lufs}; read lazily.
    private var cacheMap: [String: (s: Int, m: Int, l: Double)]?

    /// stateDir: where loudness.json lives. decoder: see `Decoder`.
    public init(stateDir: URL, library: Library, decoder: @escaping Decoder) {
        cacheFile = stateDir.appendingPathComponent(Loudness.CACHE, isDirectory: false)
        self.library = library
        self.decoder = decoder
    }

    // ------------------------------------------------------------ the meter (pure, tested)

    /// BS.1770 integrated loudness of interleaved samples (-1..1): K-weighting, 400 ms blocks, gating.
    public final class Meter {
        public let channels: Int
        private var st: [Double]                       // per channel 8 values: stage 1 and 2 filter state (x1, x2, y1, y2)
        private let b10, b11, b12, a11, a12, b20, b21, b22, a21, a22: Double
        private let step: Int                          // samples per channel in 100 ms
        private var inStep = 0
        private var stepSum = 0.0
        private var lastSteps = [Double](repeating: 0, count: 4)
        private var steps = 0
        private var blocks: [Double] = []              // mean square of each 400 ms block (75 % overlap)

        public init(_ sampleRate: Int, _ channels: Int) {
            self.channels = max(1, channels)
            st = [Double](repeating: 0, count: self.channels * 8)
            step = max(1, sampleRate / 10)
            let rate = Double(sampleRate)
            // stage 1: high shelf (+4 dB above ~1.7 kHz)
            var f0 = 1681.974450955533, q = 0.7071752369554196
            let g = 3.999843853973347
            var k = tan(Double.pi * f0 / rate)
            let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            b10 = (vh + vb * k / q + k * k) / a0
            b11 = 2 * (k * k - vh) / a0
            b12 = (vh - vb * k / q + k * k) / a0
            a11 = 2 * (k * k - 1) / a0
            a12 = (1 - k / q + k * k) / a0
            // stage 2: high pass (~38 Hz)
            f0 = 38.13547087602444
            q = 0.5003270373238773
            k = tan(Double.pi * f0 / rate)
            let d = 1 + k / q + k * k
            b20 = 1
            b21 = -2
            b22 = 1
            a21 = 2 * (k * k - 1) / d
            a22 = (1 - k / q + k * k) / d
        }

        /// Adds n frames of interleaved samples (at most what the buffer holds).
        public func add(_ samples: UnsafeBufferPointer<Float>, _ frames: Int) {
            let channels = self.channels
            let frames = min(frames, samples.count / channels)
            if frames <= 0 { return }
            st.withUnsafeMutableBufferPointer { s in
                for f in 0..<frames {
                    var sum = 0.0
                    for c in 0..<channels {
                        let o = c * 8
                        let x = Double(samples[f * channels + c])
                        let y1 = b10 * x + b11 * s[o] + b12 * s[o + 1] - a11 * s[o + 2] - a12 * s[o + 3]
                        s[o + 1] = s[o]
                        s[o] = x
                        s[o + 3] = s[o + 2]
                        s[o + 2] = y1
                        let y2 = b20 * y1 + b21 * s[o + 4] + b22 * s[o + 5] - a21 * s[o + 6] - a22 * s[o + 7]
                        s[o + 5] = s[o + 4]
                        s[o + 4] = y1
                        s[o + 7] = s[o + 6]
                        s[o + 6] = y2
                        // channel weights: 1.0 for left, right and centre (surround channels do not occur in MP3s)
                        sum += y2 * y2
                    }
                    stepSum += sum
                    inStep += 1
                    if inStep == step {
                        lastSteps[steps % 4] = stepSum / Double(step)
                        steps += 1
                        if steps >= 4 { blocks.append((lastSteps[0] + lastSteps[1] + lastSteps[2] + lastSteps[3]) / 4) }
                        inStep = 0
                        stepSum = 0
                    }
                }
            }
        }

        public func add(_ samples: [Float], _ frames: Int) {
            samples.withUnsafeBufferPointer { add($0, frames) }
        }

        /// Integrated loudness in LUFS; NaN for silence or less than 400 ms of audio.
        public func integrated() -> Double {
            let absGate = pow(10, (-70 + 0.691) / 10)
            var sum = 0.0
            var n = 0
            for z in blocks where z > absGate {
                sum += z
                n += 1
            }
            if n == 0 { return .nan }
            let relGate = sum / Double(n) * pow(10, -10 / 10.0)           // 10 LU below the ungated mean
            sum = 0
            n = 0
            for z in blocks where z > absGate && z > relGate {
                sum += z
                n += 1
            }
            return n == 0 ? .nan : -0.691 + 10 * log10(sum / Double(n))
        }
    }

    // ------------------------------------------------------------ gains (pure, tested)

    /// Loudness of an album from its songs' loudness (energy average). NaN if none is known.
    public static func albumLufs(_ songs: [Double?]) -> Double {
        var e = 0.0
        var n = 0
        for l in songs {
            guard let l = l, !l.isNaN else { continue }
            e += pow(10, l / 10)
            n += 1
        }
        return n == 0 ? .nan : 10 * log10(e / Double(n))
    }

    /// The gain in dB for a song: album mode prefers the album's ReplayGain / loudness, track mode the song's; a
    /// ReplayGain tag beats a measurement; unknown songs get fallbackDb. Never louder than the file (max 0 dB).
    public static func gainDb(_ mode: String, _ rgTrack: Double, _ rgAlbum: Double, _ lufs: Double, _ albumLufs: Double,
                              _ fallbackDb: Double) -> Double {
        var g = Double.nan
        if mode == "album" {
            if !rgAlbum.isNaN { g = rgAlbum } else if !albumLufs.isNaN { g = TARGET_LUFS - albumLufs }
        }
        if g.isNaN {
            if !rgTrack.isNaN { g = rgTrack } else if !lufs.isNaN { g = TARGET_LUFS - lufs } else { g = fallbackDb }
        }
        return javaMax(MAX_CUT_DB, javaMin(0, g))
    }

    /// The ReplayGain tags to write for songs that were measured but have no ReplayGain tag yet, in library order:
    /// (id, track gain, album gain (NaN when not every song of the album is known)). Gains are rounded to 0.01 dB.
    /// For the album average a song's ReplayGain tag counts, else its measurement. (A LinkedHashMap in Java.)
    public static func tagsToWrite(_ tracks: [Library.Track], _ measured: [String: Double])
        -> [(id: String, track: Double, album: Double)] {
        var albums: [String: [Double?]] = [:]
        var complete: [String: Bool] = [:]
        for t in tracks {
            if t.album.isEmpty { continue }
            let k = t.albumKey()
            let l = measured[t.id]
            // like gainDb: a ReplayGain tag beats a measurement
            let v = !t.rgTrack.isNaN ? TARGET_LUFS - t.rgTrack : (l ?? .nan)
            if albums[k] == nil {
                albums[k] = []
                complete[k] = true
            }
            if v.isNaN { complete[k] = false } else { albums[k]!.append(v) }
        }
        var out: [(id: String, track: Double, album: Double)] = []
        var seen = Set<String>()
        for t in tracks {
            guard let l = measured[t.id], !l.isNaN, t.rgTrack.isNaN else { continue }
            var album = Double.nan
            if !t.album.isEmpty && complete[t.albumKey()] == true {
                album = round2(TARGET_LUFS - albumLufs(albums[t.albumKey()]!))
            }
            let e = (id: t.id, track: round2(TARGET_LUFS - l), album: album)
            if seen.insert(t.id).inserted { out.append(e) } else if let i = out.firstIndex(where: { $0.id == t.id }) {
                out[i] = e                                 // Map.put on an existing key keeps its place
            }
        }
        return out
    }

    private static func round2(_ d: Double) -> Double {
        Double(AudioFx.javaRound(d * 100)) / 100.0
    }

    /// Writes the measured loudness into the files as ReplayGain (see tagsToWrite). Returns how many were written.
    @discardableResult
    public func writeTags(_ cancel: Cancel, _ p: Progress?) -> Int {
        let all = library.tracks()
        var measured: [String: Double] = [:]
        for t in all { measured[t.id] = cached(t) }
        let todo = Loudness.tagsToWrite(all, measured)
        var done = 0
        for e in todo {
            if cancel.get() { break }
            var ch: [String: Any] = ["rgTrack": e.track]
            if !e.album.isNaN { ch["rgAlbum"] = e.album }
            if library.setTags(e.id, ch, nil, false) == nil { done += 1 }
            p?(done, todo.count, e.id)
        }
        if done > 0 { library.scan() }
        Logs.i("ReplayGain written to \(done) songs")
        return done
    }

    /// How many songs tagsToWrite would change now.
    public func tagsToWriteCount() -> Int {
        let all = library.tracks()
        var measured: [String: Double] = [:]
        for t in all { measured[t.id] = cached(t) }
        return Loudness.tagsToWrite(all, measured).count
    }

    public static func factor(_ db: Double) -> Float {
        Float(pow(10, db / 20))
    }

    // ------------------------------------------------------------ measuring a file

    /// Decodes the file and measures it; NaN if it cannot be decoded or the measurement was cancelled. Blocks for a
    /// second or two per song.
    public static func measure(_ f: URL, _ cancel: Cancel, _ decoder: Decoder) -> Double {
        var meter: Meter?
        var rate = 0, ch = 0
        do {
            try decoder(f, { r, c in
                if meter == nil || r != rate || c != ch {
                    rate = r
                    ch = c
                    meter = Meter(r, c)
                }
            }, { buf, frames in
                if cancel.get() { return false }
                meter?.add(buf, frames)
                return true
            })
        } catch {
            Logs.w("loudness: cannot decode " + f.lastPathComponent, error)
            return .nan
        }
        guard let m = meter, !cancel.get() else { return .nan }
        return m.integrated()
    }

    // ------------------------------------------------------------ cache (loudness.json: {file: {s, m, l}})

    private func cache() -> [String: (s: Int, m: Int, l: Double)] {
        lock.lock()
        defer { lock.unlock() }
        if let c = cacheMap { return c }
        var c: [String: (s: Int, m: Int, l: Double)] = [:]
        if FileManager.default.fileExists(atPath: cacheFile.path) {
            do {
                guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as? [String: Any] else {
                    throw Id3.IOError("not a JSON object")
                }
                for (k, v) in o {
                    if let e = v as? [String: Any] {
                        c[k] = (Library.optLong(e, "s", 0), Library.optLong(e, "m", 0), Library.optDouble(e, "l", .nan))
                    }
                }
            } catch {
                Logs.w("loudness cache unreadable", error)
            }
        }
        cacheMap = c
        return c
    }

    /// The measured loudness of a song, NaN if not measured (or the file changed since). Fast after the first call.
    public func cached(_ t: Library.Track) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard let e = cache()[t.id], e.s == t.size, e.m == t.modified else { return .nan }
        return e.l
    }

    public func known(_ t: Library.Track) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // a song that cannot be decoded is remembered as NaN so it is not tried again and again
        if let e = cache()[t.id], e.s == t.size, e.m == t.modified { return true }
        return !t.rgTrack.isNaN
    }

    private func store(_ t: Library.Track, _ lufs: Double) {
        lock.lock()
        defer { lock.unlock() }
        _ = cache()
        cacheMap![t.id] = (t.size, t.modified, lufs)
    }

    /// Writes the cache (after a batch of measurements).
    public func save() {
        lock.lock()
        defer { lock.unlock() }
        guard let c = cacheMap else { return }
        var o: [String: Any] = [:]
        for (k, v) in c {
            var x: [String: Any] = ["s": v.s, "m": v.m]
            if !v.l.isNaN { x["l"] = Loudness.round2(v.l) }
            o[k] = x
        }
        do {
            guard let s = Library.jsonText(o) else { throw Id3.IOError("not JSON") }
            try FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(s.utf8).write(to: cacheFile, options: .atomic)
        } catch {
            Logs.w("loudness cache not saved", error)
        }
    }

    /// Measures a song if needed (and remembers the result). Returns its loudness (NaN if unknown).
    @discardableResult
    public func ensure(_ t: Library.Track, _ cancel: Cancel) -> Double {
        if known(t) { return cached(t) }
        let t0 = Library.nowMs()
        let l = Loudness.measure(t.file, cancel, decoder)
        if cancel.get() { return .nan }
        store(t, l)
        Logs.i("loudness " + t.id + ": " + (l.isNaN ? "?" : String(format: "%.1f LUFS", l))
            + " in \(Library.nowMs() - t0) ms")
        return l
    }

    /// {measured, total, unsaved}: how many songs have a known loudness (measured or ReplayGain), how many songs
    /// there are, and how many ReplayGain tags writeTags would write.
    public func status() -> [String: Any] {
        var known = 0
        let all = library.tracks()
        for t in all where self.known(t) { known += 1 }
        return ["measured": known, "total": all.count, "unsaved": tagsToWriteCount()]
    }

    /// Measures every song not measured yet (blocks; stops when cancel is set). Returns how many were measured.
    @discardableResult
    public func measureAll(_ cancel: Cancel, _ p: Progress?) -> Int {
        let todo = library.tracks().filter { !known($0) }
        var done = 0
        for t in todo {
            if cancel.get() { break }
            ensure(t, cancel)
            done += 1
            p?(done, todo.count, t.displayTitle())
            if done % 20 == 0 { save() }
        }
        save()
        return done
    }

    // ------------------------------------------------------------ gain for a song

    /// Average gain of the measured songs: a better guess for unmeasured ones than a fixed number.
    public func fallbackDb() -> Double {
        lock.lock()
        defer { lock.unlock() }
        var sum = 0.0
        var n = 0
        for e in cache().values where !e.l.isNaN {
            sum += max(Loudness.MAX_CUT_DB, min(0, Loudness.TARGET_LUFS - e.l))
            n += 1
        }
        return n < 5 ? Loudness.DEFAULT_GAIN_DB : sum / Double(n)
    }

    /// The volume factor (0..1) for a song in the given mode ("track" or "album"). album: the song's album
    /// (Library.albumOf), nil when it has none.
    public func factorFor(_ t: Library.Track, _ album: Library.Album?, _ mode: String) -> Float {
        var albumL = Double.nan
        if mode == "album", let album = album, !t.album.isEmpty {
            albumL = Loudness.albumLufs(album.tracks.map { cached($0) })
        }
        return Loudness.factor(Loudness.gainDb(mode, t.rgTrack, t.rgAlbum, cached(t), albumL, fallbackDb()))
    }

    // ------------------------------------------------------------ Java's Math.max / Math.min (NaN wins)

    private static func javaMax(_ a: Double, _ b: Double) -> Double {
        a.isNaN || b.isNaN ? .nan : max(a, b)
    }

    private static func javaMin(_ a: Double, _ b: Double) -> Double {
        a.isNaN || b.isNaN ? .nan : min(a, b)
    }
}
