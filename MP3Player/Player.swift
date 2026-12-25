// The native player: a queue played through AVAudioEngine, with shuffle, repeat, seeking, the lock screen and Control
// Center, interruptions, and the queue remembered across restarts (phase 1), and the sound features of phase 2:
// gapless playback, speed with the pitch kept, equalizer and bass, crossfade, volume normalisation, skip silence,
// A–B repeat, the sleep timer and resuming long songs. The rules are Android's (PlaybackService, Crossfader).
//
//   deck A ─┐
//           ├─ mix ─ timePitch (speed) ─ eq (10 bands + bass shelf) ─ main mixer ─ output
//   deck B ─┘
//
// A song is scheduled on a deck as pieces of its file: the part between the encoder's delay and padding (gapless),
// minus the quiet stretches when skip silence is on. The next song goes onto the same deck right behind it, so
// there is no gap. A crossfade starts the next song on the other deck and fades between the two.
//
// Terms as on Android (Media3): the queue is a list of items in the order they were given ("wins" are positions in
// that list); shuffle plays them in another order. The page gets the songs in play order with their list positions.
import AVFoundation
import MediaPlayer
import MP3Core

/// The sound settings the player acts on (the page's Sound sheet, stored by SoundService).
struct SoundSettings: Equatable {
    var eq = false
    var bands: [Float] = []          // dB per band of Player.eqCenters
    var bass = 0                     // 0...100
    var crossfadeMs = 0
    var albumGapless = true
    var norm = "off"                 // off / track / album
    var skipSilence = false
    var resumeLong = true
    var resumeOnConnect = false
}

/// What the player asks of the rest of the app for the sound features (SoundService answers).
@MainActor
protocol SoundHooks: AnyObject {
    var settings: SoundSettings { get }
    /// The frames of the file that play: without the encoder's delay and padding.
    func trim(_ id: String, _ file: AVAudioFile) -> Range<Int64>
    /// Volume factor for normalisation (1 when off; a guess until the song is measured).
    func gain(_ id: String) -> Float
    /// Works out the gains of these songs in the background, then calls Player.gainsReady().
    func prepareGains(_ ids: [String])
    /// Where to continue a long song, in ms (0: from the start).
    func resumePoint(_ id: String) -> Int
    func saveResumePoint(_ id: String, durationMs: Int, positionMs: Int)
    /// Two songs next to each other on one album (they stay gapless instead of crossfading).
    func sameAlbum(_ a: String, _ b: String) -> Bool
    /// {out, in} volumes at fade progress 0...1.
    func fadeVolumes(_ p: Double) -> (out: Float, in: Float)
    /// Whether to start a crossfade now.
    func fadeDue(durationMs: Int, positionMs: Int, speed: Float, fadeMs: Int) -> Bool
}

@MainActor
final class Player {
    /// The equalizer's bands (Hz), as the page shows them.
    static let eqCenters = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let eqRangeDb: Float = 12
    private static let sleepFadeMs = 15000
    private static let tickSeconds = 0.2

    /// One entry in the queue; `uid` stays the same when items move, so the shuffle order survives edits.
    private struct Item: Codable { let uid: Int; let id: String }

    /// A song ready to schedule.
    private final class Plan {
        let uid: Int, id: String, file: AVAudioFile
        /// The frames that play (gapless trim).
        let range: Range<Int64>
        /// Quiet stretches to leave out; nil while not known.
        var cuts: [Range<Int64>]?
        var rate: Double { file.processingFormat.sampleRate }
        init(uid: Int, id: String, file: AVAudioFile, range: Range<Int64>) {
            self.uid = uid; self.id = id; self.file = file; self.range = range
        }
    }

    /// A song scheduled on a deck: its pieces, each at a node sample position.
    private final class Entry {
        let serial: Int, plan: Plan
        var pieces: [(node: Int64, range: Range<Int64>)] = []
        init(serial: Int, plan: Plan) { self.serial = serial; self.plan = plan }
    }

    private final class Deck {
        let node = AVAudioPlayerNode()
        let bus: AVAudioNodeBus
        var format: AVAudioFormat?
        /// Bumped on every stop: completion callbacks of older schedules are ignored.
        var gen = 0
        /// entries[0] is playing; entries[1], if any, follows without a gap.
        var entries: [Entry] = []
        var end: Int64 = 0
        init(bus: AVAudioNodeBus) { self.bus = bus }
    }

    private struct Fade {
        let deck: Deck, plan: Plan, started: Date, ms: Int
        var gainIn: Float
    }

    private let engine = AVAudioEngine()
    private let mix = AVAudioMixerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: Player.eqCenters.count + 1)
    private let decks = [Deck(bus: 0), Deck(bus: 1)]
    private lazy var active: Deck = decks[0]
    private var serial = 0

    private var items: [Item] = []
    private var order: [Int] = []            // uids in play order
    private var current: Int?                // uid of the current item
    private var plan: Plan?                  // the current song
    private var parkedFrame: Int64 = 0       // position while not playing
    private var nextUid = 1
    private(set) var playing = false
    private(set) var shuffle = false
    private(set) var repeatMode = "off"      // off / all / one
    private(set) var speed: Float = 1
    private var resumeAfterInterruption = false

    // volume = normalisation gain × crossfade fade-out × sleep timer fade-out
    private var songGain: Float = 1, fadeOut: Float = 1, sleepFactor: Float = 1
    private var easeTarget: Float = 1
    private var easeTimer: Timer?
    private var fade: Fade?
    private var fadeTimer: Timer?

    private(set) var sleepAt = 0             // ms since 1970 when playback stops; 0 = no timer
    private(set) var sleepSong = false       // stop at the end of this song
    private var sleepTimer: Timer?
    private var abId = "", abA = -1, abB = -1
    private var abTimer: Timer?

    private var silence: [String: [Range<Int64>]] = [:]
    private var silenceOrder: [String] = []
    private var analysing = Set<String>()
    private let analyser = DispatchQueue(label: "silence", qos: .utility)

    private var ticker: Timer?
    private var ticks = 0
    private var listenedMs = 0
    private var counted = false

    /// Called on every change; `withQueue` when the queue itself changed (BRIDGE.md, `__player`).
    var onChange: ((_ withQueue: Bool) -> Void)?
    /// Title, artist, album of a song, for the lock screen.
    var describe: ((String) -> (title: String, artist: String, album: String)?)?
    /// The cover of a song, for the lock screen.
    var artwork: ((String) -> UIImage?)?
    /// A song was listened to long enough to count as played (30 s, or half of a shorter song), as on Android.
    var onListened: ((String) -> Void)?
    /// Every tick (200 ms) while a song plays: its id, how long it has been listened to (pauses and seeks not
    /// counted) and its length. For the listening time in the stats and for scrobbling (half or four minutes).
    var onPlaying: ((_ id: String, _ listenedMs: Int, _ durationMs: Int) -> Void)?
    weak var sound: SoundHooks?
    private var settings: SoundSettings { sound?.settings ?? SoundSettings() }

    init() {
        for d in decks { engine.attach(d.node) }
        engine.attach(mix)
        engine.attach(pitch)
        engine.attach(eq)
        wire()
        setUpEq()
        observeSession()
        setUpRemoteCommands()
        restore()
    }

    // MARK: state for the page

    var currentId: String? { plan?.id ?? current.flatMap { uid in items.first { $0.uid == uid }?.id } }

    var positionMs: Int {
        guard let plan else { return 0 }
        return Int(Double(currentFrame) / plan.rate * 1000)
    }

    var durationMs: Int {
        guard let plan else { return 0 }
        return Int(Double(plan.range.upperBound) / plan.rate * 1000)
    }

    /// `{id, playing, pos, dur, shuffle, repeat, speed, sleepAt, sleepSong, ab, queue?}`
    func state(withQueue: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "id": currentId ?? "", "playing": playing, "pos": positionMs, "dur": durationMs,
            "shuffle": shuffle, "repeat": repeatMode, "speed": speed, "sleepAt": sleepAt, "sleepSong": sleepSong,
        ]
        if abB >= 0 { o["ab"] = ["id": abId, "a": abA, "b": abB] as [String: Any] } else { o["ab"] = NSNull() }
        if withQueue {
            let pos = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.uid, $0) })
            o["queue"] = [
                "ids": order.compactMap { uid in pos[uid].map { items[$0].id } },
                "wins": order.compactMap { pos[$0] },
                "at": current.flatMap { order.firstIndex(of: $0) } ?? -1,
            ]
        }
        return o
    }

    // MARK: commands from the page and the lock screen

    func playQueue(_ ids: [String], start: Int) {
        items = ids.map { Item(uid: takeUid(), id: $0) }
        guard !items.isEmpty else { stopAll(); return }
        let first = items[max(0, min(start, items.count - 1))].uid
        order = items.map(\.uid)
        if shuffle { order = [first] + order.filter { $0 != first }.shuffled() }
        changed(queue: true)
        load(first, at: 0, play: true)
    }

    func enqueue(_ ids: [String], next: Bool) {
        let new = ids.map { Item(uid: takeUid(), id: $0) }
        guard !new.isEmpty else { return }
        let wasEmpty = items.isEmpty
        if next, let cur = current, let i = items.firstIndex(where: { $0.uid == cur }), let j = order.firstIndex(of: cur) {
            items.insert(contentsOf: new, at: i + 1)
            order.insert(contentsOf: new.map(\.uid), at: j + 1)
        } else {
            items.append(contentsOf: new)
            order.append(contentsOf: new.map(\.uid))
        }
        changed(queue: true)
        if wasEmpty { load(new[0].uid, at: 0, play: false) } else { upcomingChanged() }
    }

    func togglePlay() { playing ? pause() : play() }

    func play() {
        guard let cur = current else { return }
        guard let plan, !active.entries.isEmpty else {
            // nothing scheduled (the queue played to its end, or the file was unreadable): from the start again
            let end = plan.map { parkedFrame >= $0.range.upperBound - 1 } ?? true
            load(cur, at: end ? 0 : parkedFrame, play: true, resume: false)
            return
        }
        // at the very end of the last song, play starts it again
        if parkedFrame >= plan.range.upperBound - 1 { reschedule(from: 0) }
        activateSession()
        startEngine()
        active.node.play()
        playing = engine.isRunning
        startTicker()
        changed()
        updateNowPlaying()
    }

    func pause() {
        guard playing else { return }
        parkedFrame = currentFrame
        cancelFade()
        active.node.pause()
        playing = false
        stopTicker()
        save()
        changed()
        updateNowPlaying()
    }

    func next() {
        guard let cur = current, let j = order.firstIndex(of: cur) else { return }
        if j + 1 < order.count { load(order[j + 1], at: 0, play: playing) }
        else if repeatMode == "all", let first = order.first { load(first, at: 0, play: playing) }
    }

    /// Like Media3: after the first 3 seconds back to the start of the song, else the song before.
    func prev() {
        guard let cur = current, let j = order.firstIndex(of: cur) else { return }
        if positionMs > 3000 || (j == 0 && repeatMode != "all") { seek(ms: 0); return }
        load(j > 0 ? order[j - 1] : order[order.count - 1], at: 0, play: playing)
    }

    func seek(ms: Int) {
        guard let plan else { return }
        reschedule(from: Int64(Double(max(0, ms)) / 1000 * plan.rate))
        changed()
        updateNowPlaying()
        save()
    }

    func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        let all = items.map(\.uid)
        if on, let cur = current { order = [cur] + all.filter { $0 != cur }.shuffled() }
        else if on { order = all.shuffled() }
        else { order = all }
        changed(queue: true)
        upcomingChanged()
        save()
    }

    func setRepeat(_ mode: String) {
        repeatMode = ["off", "all", "one"].contains(mode) ? mode : "off"
        changed()
        upcomingChanged()
        save()
    }

    func queueJump(_ win: Int) {
        guard items.indices.contains(win) else { return }
        load(items[win].uid, at: 0, play: true)
    }

    func queueRemove(_ win: Int) {
        guard items.indices.contains(win) else { return }
        let uid = items[win].uid
        if uid == current {
            // the current song goes: the next one takes its place (or the one before at the end)
            let j = order.firstIndex(of: uid) ?? 0
            let successor = j + 1 < order.count ? order[j + 1] : (j > 0 ? order[j - 1] : nil)
            items.remove(at: win); order.removeAll { $0 == uid }
            if let s = successor { load(s, at: 0, play: playing) } else { stopAll() }
        } else {
            items.remove(at: win); order.removeAll { $0 == uid }
            upcomingChanged()
        }
        changed(queue: true)
        save()
    }

    /// Moves a song to play right after the current one (the page offers it only without shuffle).
    func queuePlayNext(_ win: Int) {
        guard let cur = current, let to = items.firstIndex(where: { $0.uid == cur }) else { return }
        queueMove(win, to < win ? to + 1 : to)
    }

    func queueMove(_ from: Int, _ to: Int) {
        guard items.indices.contains(from), items.indices.contains(to), from != to else { return }
        let it = items.remove(at: from)
        items.insert(it, at: to)
        if !shuffle { order = items.map(\.uid) }
        changed(queue: true)
        upcomingChanged()
        save()
    }

    func queueClearUpcoming() {
        guard let cur = current, let j = order.firstIndex(of: cur) else { return }
        let gone = Set(order[(j + 1)...])
        order.removeAll { gone.contains($0) }
        items.removeAll { gone.contains($0.uid) }
        changed(queue: true)
        upcomingChanged()
        save()
    }

    /// A song file went away (deleted in the app): out of the queue.
    func forget(_ id: String) {
        while let win = items.firstIndex(where: { $0.id == id }) { queueRemove(win) }
    }

    /// 0.5×–2×, the pitch stays.
    func setSpeed(_ x: Double) {
        speed = Float(min(2, max(0.5, x)))
        cancelFade()
        pitch.rate = speed
        if abB >= 0 { scheduleAbCheck() }
        changed()
        updateNowPlaying()
    }

    /// minutes > 0: stop after that long (fading out over the last 15 s); -1: at the end of this song; 0: off.
    func setSleepTimer(_ minutes: Int) {
        clearSleep()
        if minutes > 0 {
            sleepAt = now() + minutes * 60_000
            sleepTick()
        } else if minutes < 0 {
            sleepSong = true
            cancelFade()
            dropUpcoming()
        }
        changed()
    }

    /// Loops a..b (ms) of the current song; b < 0 or b <= a turns it off.
    func setAB(_ a: Int, _ b: Int) {
        clearAb()
        defer { changed() }
        guard let id = currentId, a >= 0, b > a else { upcomingChanged(); return }
        cancelFade()
        abId = id; abA = a; abB = b
        dropUpcoming()
        let pos = positionMs
        if pos < a || pos >= b { seek(ms: a) }
        scheduleAbCheck()
    }

    /// The sound settings changed (SoundService): equalizer, bass, and what the scheduling depends on.
    func applySound(old: SoundSettings) {
        let s = settings
        setUpEq()
        if s.norm != old.norm {
            if s.norm == "off" { easeGain(1) } else { prepareGains() }
        }
        if s.crossfadeMs == 0 { cancelFade() }
        if s.skipSilence != old.skipSilence, plan != nil {
            if s.skipSilence { analyse(currentId) } else { reschedule(from: currentFrame) }
        }
        if s.crossfadeMs != old.crossfadeMs || s.albumGapless != old.albumGapless { upcomingChanged() }
    }

    /// The normalisation gains are known (SoundService): ease to the current song's.
    func gainsReady() {
        guard fade == nil, let id = currentId else { return }
        easeGain(gain(id))
    }

    // MARK: the graph

    /// mix → timePitch → eq → main mixer, at the output's sample rate.
    private func wire() {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let f = AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 44100, channels: 2)
        engine.connect(mix, to: pitch, format: f)
        engine.connect(pitch, to: eq, format: f)
        engine.connect(eq, to: engine.mainMixerNode, format: f)
        pitch.rate = speed
    }

    private func setUpEq() {
        let s = settings
        for (i, hz) in Player.eqCenters.enumerated() {
            let b = eq.bands[i]
            b.filterType = .parametric
            b.frequency = Float(hz)
            b.bandwidth = 1
            b.gain = i < s.bands.count ? max(-Player.eqRangeDb, min(Player.eqRangeDb, s.bands[i])) : 0
            b.bypass = !s.eq
        }
        // bass boost: a low shelf, up to +10 dB (Android's BassBoost at full strength is about that)
        let bass = eq.bands[Player.eqCenters.count]
        bass.filterType = .lowShelf
        bass.frequency = 100
        bass.gain = Float(s.bass) / 10
        bass.bypass = !s.eq || s.bass == 0
        // headroom for boosts, so they don't clip
        let peak = s.eq ? max(0, (s.bands.max() ?? 0), Float(s.bass) / 10) : 0
        eq.globalGain = -peak / 2
    }

    private func connect(_ d: Deck, _ format: AVAudioFormat) {
        guard d.format != format else { return }
        engine.connect(d.node, to: mix, fromBus: 0, toBus: d.bus, format: format)
        d.format = format
    }

    // MARK: scheduling

    private func makePlan(_ uid: Int) -> Plan? {
        guard let item = items.first(where: { $0.uid == uid }) else { return nil }
        do {
            let f = try AVAudioFile(forReading: Store.song(item.id))
            var r = sound?.trim(item.id, f) ?? 0..<f.length
            if r.isEmpty || r.upperBound > f.length { r = 0..<f.length }
            let p = Plan(uid: uid, id: item.id, file: f, range: r)
            p.cuts = silence[item.id]
            return p
        } catch {
            Logs.w("cannot play \(item.id)", error)
            return nil
        }
    }

    private func stop(_ d: Deck) {
        d.gen += 1
        d.node.stop()
        d.entries = []
        d.end = 0
    }

    /// Puts a song's pieces from `frame` on, behind whatever the deck has.
    private func append(_ d: Deck, _ p: Plan, from frame: Int64) {
        serial += 1
        let e = Entry(serial: serial, plan: p)
        d.entries.append(e)
        let cuts = settings.skipSilence ? (p.cuts ?? []) : []
        let parts = Silence.pieces(max(frame, p.range.lowerBound), p.range.upperBound, cutting: cuts)
        let gen = d.gen, s = e.serial
        let done: AVAudioPlayerNodeCompletionHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.songEnded(d, gen, s) } }
        }
        guard !parts.isEmpty else {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.songEnded(d, gen, s) } }
            return
        }
        for (i, r) in parts.enumerated() {
            e.pieces.append((d.end, r))
            d.end += r.upperBound - r.lowerBound
            d.node.scheduleSegment(p.file, startingFrame: r.lowerBound, frameCount: AVAudioFrameCount(r.upperBound - r.lowerBound),
                                   at: nil, completionCallbackType: .dataPlayedBack,
                                   completionHandler: i == parts.count - 1 ? done : nil)
        }
    }

    /// The current song from `frame` on (seek, or the pieces changed); the next one is put behind it again.
    private func reschedule(from frame: Int64) {
        guard let plan else { return }
        cancelFade()
        stop(active)
        parkedFrame = max(0, min(frame, plan.range.upperBound))
        append(active, plan, from: parkedFrame)
        if playing { active.node.play() }
        prescheduleNext()
    }

    /// File frame of the current song.
    private var currentFrame: Int64 {
        guard playing, let plan, let e = active.entries.first, e.plan === plan,
              let t = active.node.lastRenderTime, let p = active.node.playerTime(forNodeTime: t) else { return parkedFrame }
        let s = p.sampleTime
        for piece in e.pieces where s < piece.node + Int64(piece.range.count) {
            return piece.range.lowerBound + max(0, s - piece.node)
        }
        return plan.range.upperBound
    }

    private func load(_ uid: Int, at frame: Int64, play: Bool, tries: Int = 0, resume: Bool = true) {
        guard items.contains(where: { $0.uid == uid }) else { return }
        cancelFade()
        stop(active)
        if uid != current || frame == 0 { listenedMs = 0; counted = false }
        if uid != current { clearAb() }
        current = uid
        guard let p = makePlan(uid) else {
            // an unreadable file is skipped (at most once round the queue)
            plan = nil
            let j = order.firstIndex(of: uid) ?? 0
            if tries < order.count, j + 1 < order.count { load(order[j + 1], at: 0, play: play, tries: tries + 1); return }
            playing = false
            stopTicker()
            changed(queue: true)
            return
        }
        plan = p
        connect(active, p.file.processingFormat)
        var start = frame
        if frame == 0, resume, settings.resumeLong, let at = sound?.resumePoint(p.id), at > 0 {
            Logs.i("continuing \(p.id) at \(at / 1000) s")
            start = Int64(Double(at) / 1000 * p.rate)
        }
        parkedFrame = max(0, min(start, p.range.upperBound))
        append(active, p, from: parkedFrame)
        if play {
            activateSession()
            startEngine()
            active.node.play()
        }
        playing = play && engine.isRunning
        newSong()
        if settings.skipSilence && p.cuts == nil { analyse(p.id) }
        prescheduleNext()
    }

    /// What changes with every new current song.
    private func newSong() {
        songGain = gain(currentId)
        easeTarget = songGain
        easeTimer?.invalidate()
        fadeOut = 1
        applyVolume()
        prepareGains()
        playing ? startTicker() : stopTicker()
        changed(queue: true)
        updateNowPlaying(newSong: true)
        save()
    }

    /// The song after `uid`, as the player will play it.
    private func upcoming(after uid: Int) -> Int? {
        if repeatMode == "one" { return uid }
        guard let j = order.firstIndex(of: uid) else { return nil }
        if j + 1 < order.count { return order[j + 1] }
        return repeatMode == "all" ? order.first : nil
    }

    /// Puts the next song right behind the current one on the deck, when it should follow without a gap.
    private func prescheduleNext() {
        guard let cur = current, let p = plan, active.entries.count == 1, active.entries[0].plan === p,
              fade == nil, !sleepSong, abB < 0, let n = upcoming(after: cur),
              let nextId = items.first(where: { $0.uid == n })?.id else { return }
        let s = settings
        if s.crossfadeMs > 0 && !(s.albumGapless && (sound?.sameAlbum(p.id, nextId) ?? false)) { return }
        if s.skipSilence && silence[nextId] == nil { analyse(nextId); return }   // comes back here when known
        guard let np = makePlan(n), np.file.processingFormat == active.format else { return }
        append(active, np, from: np.range.lowerBound)
    }

    /// The queue, repeat or shuffle changed: the song behind the current one may be another now.
    private func upcomingChanged() {
        guard let cur = current, active.entries.count > 1 else { prescheduleNext(); return }
        let want = sleepSong || abB >= 0 ? nil : upcoming(after: cur)
        if active.entries[1].plan.uid != want { reschedule(from: currentFrame) }
    }

    /// Takes the next song off the deck (sleep timer at the end of the song, A–B repeat).
    private func dropUpcoming() {
        if active.entries.count > 1 { reschedule(from: currentFrame) }
    }

    private func songEnded(_ d: Deck, _ gen: Int, _ serial: Int) {
        guard gen == d.gen, let first = d.entries.first, first.serial == serial else { return }
        if d !== active { return }                       // the fading-in deck never ends first in practice
        d.entries.removeFirst()
        if fade != nil { finishFade(); return }
        let ended = first.plan
        if sleepSong {
            // "stop at the end of this song": the next one waits, paused at its start
            clearSleep()
            stop(active)
            if let n = upcoming(after: ended.uid), n != ended.uid || repeatMode == "one" {
                load(n, at: 0, play: false)
            } else {
                parkedFrame = ended.range.upperBound; playing = false; stopTicker(); changed(); updateNowPlaying()
            }
            return
        }
        if let next = d.entries.first {
            // gapless: the next song is already playing on this deck
            current = next.plan.uid
            plan = next.plan
            listenedMs = 0; counted = false
            clearAb()
            newSong()
            if settings.resumeLong, let at = sound?.resumePoint(next.plan.id), at > 0 {
                reschedule(from: Int64(Double(at) / 1000 * next.plan.rate))
            } else {
                prescheduleNext()
            }
            if settings.skipSilence && next.plan.cuts == nil { analyse(next.plan.id) }
            return
        }
        if let n = upcoming(after: ended.uid) { load(n, at: 0, play: true, resume: true); return }
        // the end of the queue: stay on the last song, at its end
        parkedFrame = ended.range.upperBound
        playing = false
        stopTicker()
        changed()
        updateNowPlaying()
        save()
    }

    private func stopAll() {
        cancelFade()
        stop(active)
        items = []; order = []; current = nil; plan = nil
        playing = false
        clearAb()
        stopTicker()
        changed(queue: true)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        save()
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        do { try engine.start() } catch { Logs.w("audio engine start", error) }
    }

    private func takeUid() -> Int { defer { nextUid += 1 }; return nextUid }

    private func changed(queue: Bool = false) {
        onChange?(queue)
    }

    // MARK: skip silence

    /// Finds a song's quiet stretches in the background; the schedule is updated when they are known.
    private func analyse(_ id: String?) {
        guard let id, silence[id] == nil, !analysing.contains(id) else { return }
        analysing.insert(id)
        let url = Store.song(id)
        analyser.async {
            let cuts = Player.findSilence(url) ?? []
            DispatchQueue.main.async { MainActor.assumeIsolated { self.analysed(id, cuts) } }
        }
    }

    private func analysed(_ id: String, _ cuts: [Range<Int64>]) {
        analysing.remove(id)
        silence[id] = cuts
        silenceOrder.append(id)
        if silenceOrder.count > 30 { silence[silenceOrder.removeFirst()] = nil }
        guard settings.skipSilence else { return }
        if let p = plan, p.id == id, p.cuts == nil {
            p.cuts = cuts
            let at = currentFrame
            if cuts.contains(where: { $0.upperBound > at }) { reschedule(from: at); return }
        }
        prescheduleNext()
    }

    nonisolated private static func findSilence(_ url: URL) -> [Range<Int64>]? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let format = f.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else { return nil }
        let finder = Silence.Finder(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        while f.framePosition < f.length {
            do { try f.read(into: buf) } catch { return nil }
            guard buf.frameLength > 0, let ch = buf.floatChannelData else { break }
            finder.add(channelData: (0..<Int(format.channelCount)).map { UnsafePointer(ch[$0]) }, frames: Int(buf.frameLength))
        }
        return finder.cuts()
    }

    // MARK: volume (normalisation, crossfade, sleep timer)

    private func gain(_ id: String?) -> Float {
        guard let id, settings.norm != "off" else { return 1 }
        return sound?.gain(id) ?? 1
    }

    private func applyVolume() {
        active.node.volume = songGain * fadeOut * sleepFactor
        if let f = fade { f.deck.node.volume = f.gainIn * fadeVolumes(fadeProgress(f)).in * sleepFactor }
    }

    /// The current and the next two songs.
    private func prepareGains() {
        guard settings.norm != "off", var uid = current else { return }
        var ids: [String] = []
        for _ in 0..<3 {
            if let id = items.first(where: { $0.uid == uid })?.id { ids.append(id) }
            guard let n = upcoming(after: uid), n != uid else { break }
            uid = n
        }
        sound?.prepareGains(ids)
    }

    /// Moves the song's volume to a new level over about a second (no jump in the middle of a song).
    private func easeGain(_ target: Float) {
        easeTarget = target
        easeTimer?.invalidate()
        guard abs(target - songGain) > 0.005 else { return }
        easeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.easeStep() }
        }
    }

    private func easeStep() {
        let d = easeTarget - songGain
        if abs(d) <= 0.02 { songGain = easeTarget } else { songGain += (d > 0 ? 1 : -1) * max(0.02, abs(d) / 6) }
        applyVolume()
        if songGain == easeTarget { easeTimer?.invalidate(); easeTimer = nil }
    }

    // MARK: crossfade

    private func fadeVolumes(_ p: Double) -> (out: Float, in: Float) {
        sound?.fadeVolumes(p) ?? (out: Float(cos(p * .pi / 2)), in: Float(sin(p * .pi / 2)))
    }

    private func fadeProgress(_ f: Fade) -> Double {
        min(1, max(0, Date().timeIntervalSince(f.started) * 1000 / Double(max(1, f.ms))))
    }

    /// Checked every 200 ms while playing.
    private func watchFade() {
        let s = settings
        guard playing, fade == nil, s.crossfadeMs > 0, !sleepSong, abB < 0, active.entries.count == 1,
              let cur = current, let p = plan, let n = upcoming(after: cur), n != cur,
              let nextId = items.first(where: { $0.uid == n })?.id else { return }
        if s.albumGapless && (sound?.sameAlbum(p.id, nextId) ?? false) { return }
        let dur = durationMs, pos = positionMs
        guard sound?.fadeDue(durationMs: dur, positionMs: pos, speed: speed, fadeMs: s.crossfadeMs) == true else { return }
        // a sleep timer that stops during or right after the fade fades out on its own
        let left = Int(Double(dur - pos) / Double(speed))
        if sleepAt > 0 && sleepAt - now() <= left + Player.sleepFadeMs + 2000 { return }
        startFade(n, ms: left)
    }

    private func startFade(_ uid: Int, ms: Int) {
        guard let np = makePlan(uid) else { return }
        let d = decks.first { $0 !== active }!
        stop(d)
        connect(d, np.file.processingFormat)
        d.node.volume = 0
        append(d, np, from: np.range.lowerBound)
        d.node.play()
        fade = Fade(deck: d, plan: np, started: Date(), ms: max(ms, 1), gainIn: gain(np.id))
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fadeStep() }
        }
    }

    private func fadeStep() {
        guard let f = fade else { fadeTimer?.invalidate(); return }
        let p = fadeProgress(f)
        fadeOut = fadeVolumes(p).out
        applyVolume()
        if p >= 1 { finishFade() }
    }

    /// The old song is over (or the fade time is up): the new deck takes over.
    private func finishFade() {
        guard let f = fade else { return }
        fadeTimer?.invalidate(); fadeTimer = nil
        fade = nil
        stop(active)
        active = f.deck
        current = f.plan.uid
        plan = f.plan
        listenedMs = 0; counted = false
        clearAb()
        newSong()
        songGain = f.gainIn
        applyVolume()
        if settings.skipSilence && f.plan.cuts == nil { analyse(f.plan.id) }
        prescheduleNext()
    }

    /// Stops a running fade: the next song is dropped and the playing one is at full volume again.
    private func cancelFade() {
        guard let f = fade else { return }
        fadeTimer?.invalidate(); fadeTimer = nil
        fade = nil
        stop(f.deck)
        fadeOut = 1
        applyVolume()
    }

    // MARK: sleep timer and A–B repeat

    private func sleepTick() {
        sleepTimer?.invalidate()
        guard sleepAt > 0 else { return }
        let left = sleepAt - now()
        if left <= 0 {
            cancelFade()
            pause()
            clearSleep()
            changed()
            return
        }
        if left < Player.sleepFadeMs && playing {
            sleepFactor = Float(left) / Float(Player.sleepFadeMs)
            applyVolume()
        }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: left < Player.sleepFadeMs ? 0.25 : 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepTick() }
        }
    }

    private func clearSleep() {
        sleepTimer?.invalidate(); sleepTimer = nil
        let was = sleepSong
        sleepAt = 0
        sleepSong = false
        sleepFactor = 1
        applyVolume()
        if was { upcomingChanged() }
    }

    private func scheduleAbCheck() {
        abTimer?.invalidate()
        guard abB >= 0 else { return }
        let left = Double(abB - positionMs) / Double(max(0.5, speed))
        abTimer = Timer.scheduledTimer(withTimeInterval: max(0.02, min(0.25, left / 1000)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.abCheck() }
        }
    }

    private func abCheck() {
        guard abB >= 0 else { return }
        guard currentId == abId else { clearAb(); changed(); return }      // another song: the loop was for the old one
        if positionMs >= abB { seek(ms: abA) }
        scheduleAbCheck()
    }

    private func clearAb() {
        abTimer?.invalidate(); abTimer = nil
        abA = -1; abB = -1; abId = ""
    }

    // MARK: position ticker (the page's progress bar once a second; the crossfade is watched every 200 ms)

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: Player.tickSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    private func tick() {
        ticks += 1
        watchFade()
        if playing, let id = currentId {
            listenedMs += Int(Player.tickSeconds * 1000)
            let d = durationMs
            if !counted, listenedMs >= (d > 0 ? min(30000, d / 2) : 30000) { counted = true; onListened?(id) }
            onPlaying?(id, listenedMs, d)
        }
        if ticks % 5 == 0 { changed() }
        if ticks % 50 == 0 { save() }                    // the position survives the app being killed
    }

    // MARK: audio session

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: .default)
            try s.setActive(true)
        } catch { Logs.w("audio session", error) }
    }

    private func observeSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.interrupted(n) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            MainActor.assumeIsolated { self?.routeChanged(reason) }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // the output changed (sample rate, device): the engine stopped; carry on where it was
            MainActor.assumeIsolated { self?.engineReset() }
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason) {
        switch reason {
        case .oldDeviceUnavailable:
            pause()                                          // headphones unplugged / Bluetooth gone, as every player does
        case .newDeviceAvailable:
            // headphones, a speaker or the car connected: play, when the user asked for it in the settings
            guard settings.resumeOnConnect, !playing, current != nil else { return }
            Logs.i("output connected: playing")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, !playing else { return }
                play()
            }
        default:
            break
        }
    }

    private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            resumeAfterInterruption = playing
            pause()
        } else {
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            if resumeAfterInterruption && opts.contains(.shouldResume) { play() }
            resumeAfterInterruption = false
        }
    }

    private func engineReset() {
        let frame = currentFrame, wasPlaying = playing
        cancelFade()
        for d in decks { stop(d); d.format = nil }
        wire()
        guard let cur = current else { return }
        load(cur, at: frame, play: wasPlaying, resume: false)
    }

    // MARK: lock screen and Control Center

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.prev(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(ms: Int(e.positionTime * 1000))
            return .success
        }
    }

    private var artworkFor: String?
    private var artworkItem: MPMediaItemArtwork?

    /// The current song's cover changed: Now Playing reads it again.
    func artworkChanged() {
        artworkFor = nil
        updateNowPlaying()
    }

    private func updateNowPlaying(newSong: Bool = false) {
        guard let id = currentId else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        let d = describe?(id)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: d?.title.isEmpty == false ? d!.title : (id as NSString).deletingPathExtension,
            MPMediaItemPropertyArtist: d?.artist ?? "",
            MPMediaItemPropertyAlbumTitle: d?.album ?? "",
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? Double(speed) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(speed),
        ]
        if newSong || artworkFor != id {
            artworkFor = id
            artworkItem = artwork?(id).map { img in MPMediaItemArtwork(boundsSize: img.size) { _ in img } }
        }
        if let a = artworkItem { info[MPMediaItemPropertyArtwork] = a }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: remembered queue (queue.json)

    private struct Saved: Codable {
        var items: [Item]; var order: [Int]; var current: Int?; var posMs: Int; var shuffle: Bool; var repeatMode: String
        var speed: Float?
    }

    func save() {
        let pos = positionMs
        let s = Saved(items: items, order: order, current: current, posMs: pos, shuffle: shuffle, repeatMode: repeatMode,
                      speed: speed)
        guard let d = try? JSONEncoder().encode(s), let text = String(data: d, encoding: .utf8) else { return }
        Store.writeText("queue.json", text)
        if let id = currentId, durationMs > 0, settings.resumeLong {
            sound?.saveResumePoint(id, durationMs: durationMs, positionMs: pos)
        }
    }

    /// Back where the app left off: same queue and song, paused at the same place.
    private func restore() {
        guard let text = Store.readText("queue.json"), let d = text.data(using: .utf8),
              let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        items = s.items.filter { Store.fm.fileExists(atPath: Store.song($0.id).path) }
        let alive = Set(items.map(\.uid))
        order = s.order.filter { alive.contains($0) }
        shuffle = s.shuffle
        repeatMode = s.repeatMode
        speed = min(2, max(0.5, s.speed ?? 1))
        pitch.rate = speed
        nextUid = (items.map(\.uid).max() ?? 0) + 1
        guard let cur = s.current, alive.contains(cur),
              let item = items.first(where: { $0.uid == cur }),
              let f = try? AVAudioFile(forReading: Store.song(item.id)) else { return }
        // opened and scheduled, but paused: the page shows the song and its position, play carries on
        load(cur, at: Int64(Double(s.posMs) / 1000 * f.processingFormat.sampleRate), play: false, resume: false)
    }
}
