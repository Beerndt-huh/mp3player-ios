// The native player (phase 1 of docs/IOS_PORT_PLAN.md): a queue played through AVAudioEngine, with shuffle,
// repeat, seeking, the lock screen and Control Center, interruptions, and the queue remembered across restarts.
// Phase 2 adds speed, EQ, crossfade, gapless trimming and normalisation as more nodes in the same engine.
//
// Terms as on Android (Media3): the queue is a list of items in the order they were given ("wins" are positions in
// that list); shuffle plays them in another order. The page gets the songs in play order with their list positions.
import AVFoundation
import MediaPlayer
import MP3Core

@MainActor
final class Player {
    /// One entry in the queue; `uid` stays the same when items move, so the shuffle order survives edits.
    private struct Item: Codable { let uid: Int; let id: String }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var file: AVAudioFile?
    private var connectedFormat: AVAudioFormat?
    /// The file frame the current segment started at (position = this + frames the node has played since).
    private var segmentStart: AVAudioFramePosition = 0
    /// Position while nothing is scheduled (stopped, or the engine is not running).
    private var parkedFrame: AVAudioFramePosition = 0
    /// Bumped on every new schedule: end-of-file callbacks from older schedules (stop, seek) are ignored.
    private var generation = 0

    private var items: [Item] = []
    private var order: [Int] = []            // uids in play order
    private var current: Int?                // uid of the current item
    private var nextUid = 1
    private(set) var playing = false
    private(set) var shuffle = false
    private(set) var repeatMode = "off"      // off / all / one
    private var ticker: Timer?
    private var resumeAfterInterruption = false

    /// Called on every change; `withQueue` when the queue itself changed (BRIDGE.md, `__player`).
    var onChange: ((_ withQueue: Bool) -> Void)?
    /// Title, artist, album of a song, for the lock screen.
    var describe: ((String) -> (title: String, artist: String, album: String)?)?
    /// The cover of a song, for the lock screen.
    var artwork: ((String) -> UIImage?)?
    /// A song was listened to long enough to count as played (30 s, or half of a shorter song), as on Android.
    var onListened: ((String) -> Void)?

    init() {
        engine.attach(node)
        observeSession()
        setUpRemoteCommands()
        restore()
    }

    // MARK: state for the page

    var currentId: String? { current.flatMap { uid in items.first { $0.uid == uid }?.id } }

    var positionMs: Int {
        guard let file else { return 0 }
        return Int(Double(currentFrame) / file.processingFormat.sampleRate * 1000)
    }

    var durationMs: Int {
        guard let file else { return 0 }
        return Int(Double(file.length) / file.processingFormat.sampleRate * 1000)
    }

    /// `{id, playing, pos, dur, shuffle, repeat, speed, sleepAt, sleepSong, ab, queue?}`
    func state(withQueue: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "id": currentId ?? "", "playing": playing, "pos": positionMs, "dur": durationMs,
            "shuffle": shuffle, "repeat": repeatMode,
            "speed": 1, "sleepAt": 0, "sleepSong": false, "ab": NSNull(),   // phase 2
        ]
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
        if wasEmpty { load(new[0].uid, at: 0, play: false) }
    }

    func togglePlay() { playing ? pause() : play() }

    func play() {
        guard let cur = current else { return }
        if file == nil { load(cur, at: parkedFrame, play: true); return }
        // at the very end of the last song, play starts it again
        if let file, currentFrame >= file.length - 1 { seek(toFrame: 0) }
        activateSession()
        startEngine()
        if !node.isPlaying { node.play() }
        playing = true
        startTicker()
        changed()
        updateNowPlaying()
    }

    func pause() {
        guard playing else { return }
        parkedFrame = currentFrame
        node.pause()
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
        guard let file else { return }
        seek(toFrame: AVAudioFramePosition(Double(ms) / 1000 * file.processingFormat.sampleRate))
    }

    func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        let all = items.map(\.uid)
        if on, let cur = current { order = [cur] + all.filter { $0 != cur }.shuffled() }
        else if on { order = all.shuffled() }
        else { order = all }
        changed(queue: true)
        save()
    }

    func setRepeat(_ mode: String) {
        repeatMode = ["off", "all", "one"].contains(mode) ? mode : "off"
        changed()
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
        save()
    }

    func queueClearUpcoming() {
        guard let cur = current, let j = order.firstIndex(of: cur) else { return }
        let gone = Set(order[(j + 1)...])
        order.removeAll { gone.contains($0) }
        items.removeAll { gone.contains($0.uid) }
        changed(queue: true)
        save()
    }

    /// A song file went away (deleted in the app): out of the queue.
    func forget(_ id: String) {
        while let win = items.firstIndex(where: { $0.id == id }) { queueRemove(win) }
    }

    // MARK: playing a file

    private func load(_ uid: Int, at frame: AVAudioFramePosition, play: Bool, tries: Int = 0) {
        guard let item = items.first(where: { $0.uid == uid }) else { return }
        generation += 1
        node.stop()
        if uid != current || frame == 0 { listenedMs = 0; counted = false }
        current = uid
        do {
            let f = try AVAudioFile(forReading: Store.song(item.id))
            file = f
            if connectedFormat != f.processingFormat {
                engine.connect(node, to: engine.mainMixerNode, format: f.processingFormat)
                connectedFormat = f.processingFormat
            }
            parkedFrame = max(0, min(frame, f.length))
            schedule(from: parkedFrame)
            if play {
                activateSession()
                startEngine()
                node.play()
            }
            playing = play && engine.isRunning
        } catch {
            // an unreadable file is skipped (at most once round the queue)
            Logs.w("cannot play \(item.id)", error)
            file = nil
            let j = order.firstIndex(of: uid) ?? 0
            if tries < order.count, j + 1 < order.count { load(order[j + 1], at: 0, play: play, tries: tries + 1); return }
            playing = false
        }
        playing ? startTicker() : stopTicker()
        changed(queue: true)
        updateNowPlaying(newSong: true)
        save()
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file, frame < file.length else { return }
        segmentStart = frame
        let gen = generation
        node.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(file.length - frame), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.segmentEnded(gen) }
        }
    }

    private func seek(toFrame frame: AVAudioFramePosition) {
        guard let file else { return }
        generation += 1
        let wasPlaying = node.isPlaying
        node.stop()
        parkedFrame = max(0, min(frame, file.length))
        schedule(from: parkedFrame)
        if wasPlaying && playing { node.play() }
        changed()
        updateNowPlaying()
        save()
    }

    private var currentFrame: AVAudioFramePosition {
        guard node.isPlaying, let t = node.lastRenderTime, let p = node.playerTime(forNodeTime: t) else { return parkedFrame }
        return min(segmentStart + p.sampleTime, file?.length ?? 0)
    }

    private func segmentEnded(_ gen: Int) {
        guard gen == generation, let cur = current, let j = order.firstIndex(of: cur) else { return }
        if repeatMode == "one" { load(cur, at: 0, play: true); return }
        if j + 1 < order.count { load(order[j + 1], at: 0, play: true); return }
        if repeatMode == "all", let first = order.first { load(first, at: 0, play: true); return }
        // the end of the queue: stay on the last song, at its end
        parkedFrame = file?.length ?? 0
        playing = false
        stopTicker()
        changed()
        updateNowPlaying()
        save()
    }

    private func stopAll() {
        generation += 1
        node.stop()
        items = []; order = []; current = nil; file = nil
        playing = false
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

    // MARK: position ticker (the page's progress bar, about once a second while playing)

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    private var ticks = 0
    private var listenedMs = 0
    private var counted = false
    private func tick() {
        changed()
        if playing, !counted, let id = currentId {
            listenedMs += 1000
            let d = durationMs
            if listenedMs >= (d > 0 ? min(30000, d / 2) : 30000) { counted = true; onListened?(id) }
        }
        ticks += 1
        if ticks % 10 == 0 { save() }          // the position survives the app being killed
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
            // headphones unplugged / Bluetooth gone: pause, as every player does
            guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // the output changed (sample rate, device): the engine stopped; carry on where it was
            MainActor.assumeIsolated { self?.engineReset() }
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
        guard let cur = current else { return }
        let frame = currentFrame, wasPlaying = playing
        connectedFormat = nil
        load(cur, at: frame, play: wasPlaying)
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

    private func updateNowPlaying(newSong: Bool = false) {
        guard let id = currentId else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        let d = describe?(id)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: d?.title.isEmpty == false ? d!.title : (id as NSString).deletingPathExtension,
            MPMediaItemPropertyArtist: d?.artist ?? "",
            MPMediaItemPropertyAlbumTitle: d?.album ?? "",
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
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
    }

    func save() {
        let s = Saved(items: items, order: order, current: current, posMs: positionMs, shuffle: shuffle, repeatMode: repeatMode)
        guard let d = try? JSONEncoder().encode(s), let text = String(data: d, encoding: .utf8) else { return }
        Store.writeText("queue.json", text)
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
        nextUid = (items.map(\.uid).max() ?? 0) + 1
        guard let cur = s.current, alive.contains(cur),
              let item = items.first(where: { $0.uid == cur }),
              let f = try? AVAudioFile(forReading: Store.song(item.id)) else { return }
        // opened and scheduled, but paused: the page shows the song and its position, play carries on
        load(cur, at: AVAudioFramePosition(Double(s.posMs) / 1000 * f.processingFormat.sampleRate), play: false)
    }
}
