// The Sound sheet's side of the bridge (BRIDGE.md, "Sound") and what the player asks for its sound features:
// the stored settings (AudioFx), volume normalisation (Loudness), crossfade rules (Crossfader), resume points and
// gapless trimming (Mp3Info). The logic is MP3Core's, ported from the Android app.
import AVFoundation
import MP3Core

@MainActor
final class SoundService: SoundHooks {
    private(set) var settings = SoundSettings()
    private var raw: [String: Any] = [:]

    private let fx = AudioFx(Store.state)
    private let resume = ResumePoints(Store.state)
    private let lib: Library
    private let loud: Loudness
    private let bridge: Bridge
    private weak var player: Player?

    /// Normalisation factors of the queued songs, worked out in the background.
    private var gains: [String: Float] = [:]
    private var fallbackGain: Float = 1
    private let measurer = DispatchQueue(label: "loudness", qos: .utility)
    private let job = DispatchQueue(label: "loudness job", qos: .userInitiated)
    private let stopMeasuring = Loudness.Cancel()
    private let stopJob = Loudness.Cancel()
    /// Gapless trims by song, read once (the file's header).
    private var trims: [String: (start: Int64, end: Int64)] = [:]

    init(bridge: Bridge, player: Player, library: Library) {
        self.bridge = bridge
        self.player = player
        lib = library
        loud = Loudness(stateDir: Store.state, library: library, decoder: SoundService.decode)
        reload()
        register()
        player.sound = self
        player.applySound(old: SoundSettings())
    }

    // MARK: settings

    /// After a restored backup: the settings file changed underneath (Android re-applies the sound then too).
    func reloadSettings() {
        let old = settings
        reload()
        gains = [:]
        player?.applySound(old: old)
    }

    private func reload() {
        raw = fx.load()
        var s = SoundSettings()
        s.eq = bool("eq", false)
        s.bands = AudioFx.wantedBands(raw, AudioFx.iosCenters).map { Float($0) }
        s.bass = int("bass", 0)
        s.crossfadeMs = int("crossfade", 0) * 1000
        s.albumGapless = bool("albumGapless", true)
        s.norm = raw["norm"] as? String ?? "off"
        s.skipSilence = bool("skipSilence", false)
        s.resumeLong = bool("resumeLong", true)
        s.resumeOnConnect = bool("resumeOnConnect", false)
        settings = s
    }

    private func bool(_ k: String, _ d: Bool) -> Bool { (raw[k] as? Bool) ?? (raw[k] as? NSNumber)?.boolValue ?? d }
    private func int(_ k: String, _ d: Int) -> Int { (raw[k] as? Int) ?? (raw[k] as? NSNumber)?.intValue ?? d }

    private func register() {
        let b = bridge
        b.on("getSound") { [unowned self] _ in
            json(["settings": fx.load(),
                  "info": AudioFx.info(centers: AudioFx.iosCenters, minDb: AudioFx.IOS_MIN_DB, maxDb: AudioFx.IOS_MAX_DB,
                                       available: true, bass: true)])
        }
        b.on("setSound") { [unowned self] a in
            fx.save(a.str(0))
            let old = settings
            reload()
            if settings.norm != old.norm { gains = [:] }
            player?.applySound(old: old)
            return nil
        }
        b.on("loudnessStatus") { [unowned self] _ in json(loud.status()) }
        b.on("measureLoudness") { [unowned self] _ in
            stopJob.set(false)
            let loud = loud, stop = stopJob
            job.async {
                let n = loud.measureAll(stop) { done, total, name in
                    Task { @MainActor in b.call("__loud", ["type": "progress", "done": done, "total": total, "name": name]) }
                }
                Task { @MainActor in b.call("__loud", ["type": "done", "measured": n, "stopped": stop.get()]) }
            }
            return nil
        }
        b.on("measureLoudnessStop") { [unowned self] _ in stopJob.set(true); return nil }
        b.on("writeReplayGain") { [unowned self] _ in
            stopJob.set(false)
            let loud = loud, stop = stopJob
            job.async {
                let n = loud.writeTags(stop) { done, total, _ in
                    Task { @MainActor in b.call("__loud", ["type": "saving", "done": done, "total": total]) }
                }
                Task { @MainActor in b.call("__loud", ["type": "saved", "saved": n]) }
            }
            return nil
        }
    }

    // MARK: SoundHooks

    func trim(_ id: String, _ file: AVAudioFile) -> Range<Int64> {
        let len = file.length
        if let t = trims[id], t.start + t.end < len { return t.start..<(len - t.end) }
        var start: Int64 = 0, end: Int64 = 0
        let m = Mp3Info.read(Store.song(id))
        if m.hasGapless && m.totalSamples > 0 {
            let total = Int64(m.totalSamples), playable = Int64(m.playableSamples), spf = Int64(m.samplesPerFrame)
            if abs(len - playable) <= abs(len - total) && abs(len - playable) < spf {
                // Core Audio read the LAME tag itself: the file's frames are already the music only
            } else {
                start = Int64(m.trimStart)
                end = Int64(m.trimEnd)
                // the Info frame decoded as one frame of silence
                if abs(len - total - spf) < abs(len - total) { start += spf }
            }
        }
        if start + end >= len { start = 0; end = 0 }
        trims[id] = (start, end)
        if trims.count > 200 { trims = [id: (start, end)] }
        return start..<(len - end)
    }

    func gain(_ id: String) -> Float { gains[id] ?? fallbackGain }

    func prepareGains(_ ids: [String]) {
        let mode = settings.norm
        guard mode != "off" else { return }
        let lib = lib, loud = loud, stop = stopMeasuring
        measurer.async {
            let fallback = Loudness.factor(loud.fallbackDb())
            var found: [String: Float] = [:]
            var measured = false
            for id in ids {
                guard let t = lib.find(id) else { continue }
                if !loud.known(t) {
                    loud.ensure(t, stop)
                    measured = true
                }
                found[id] = loud.factorFor(t, t.album.isEmpty ? nil : lib.albumOf(t), mode)
            }
            if measured { loud.save() }
            Task { @MainActor [weak self] in
                guard let self, settings.norm == mode else { return }
                fallbackGain = fallback
                gains.merge(found) { $1 }
                if gains.count > 300 { gains = found }
                player?.gainsReady()
            }
        }
    }

    func resumePoint(_ id: String) -> Int { resume.get(id) }

    func saveResumePoint(_ id: String, durationMs: Int, positionMs: Int) {
        resume.save(id, durationMs, positionMs)
    }

    func sameAlbum(_ a: String, _ b: String) -> Bool {
        Crossfader.sameAlbum(lib.peek(a), lib.peek(b), true)
    }

    func fadeVolumes(_ p: Double) -> (out: Float, in: Float) {
        let v = Crossfader.volumes(p)
        return (v[0], v[1])
    }

    func fadeDue(durationMs: Int, positionMs: Int, speed: Float, fadeMs: Int) -> Bool {
        Crossfader.due(durationMs, positionMs, speed, fadeMs)
    }

    // MARK: decoding for the loudness meter

    /// Decodes a song with AVAudioFile into interleaved float samples.
    nonisolated private static func decode(_ url: URL, _ format: (Int, Int) -> Void,
                                           _ samples: (UnsafeBufferPointer<Float>, Int) -> Bool) throws {
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        let pf = f.processingFormat
        format(Int(pf.sampleRate), Int(pf.channelCount))
        guard let buf = AVAudioPCMBuffer(pcmFormat: pf, frameCapacity: 32768) else { return }
        while true {
            try f.read(into: buf)
            let n = Int(buf.frameLength)
            guard n > 0, let data = buf.floatChannelData else { return }
            if !samples(UnsafeBufferPointer(start: data[0], count: n * Int(pf.channelCount)), n) { return }
        }
    }
}
