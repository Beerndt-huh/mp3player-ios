// The online side of the bridge: covers and tags from Deezer, lyrics from LRCLIB, and scrobbling to ListenBrainz and
// Last.fm (BRIDGE.md, "Online look-ups and scrobbling"). The work is in MP3Core (TagFixer, LyricsFinder, Scrobbler),
// ported from the Android app; this class runs it off the main thread and answers through the page callbacks
// (__fix, __lyrics, __scrobble) exactly as MainActivity does.
//
// The scrobbling accounts (ListenBrainz token, Last.fm key, secret and session key) are kept in the Keychain; the
// queue of listens waiting to be sent stays in state/scrobble.json, as in Android's "scrobble" preferences.
// Android retries waiting listens with a JobScheduler job; here they go out at start, when the app comes to the
// foreground (flushSoon), with the next scrobble, and with "Send now".
import Foundation
import Security
import UIKit
import MP3Core

@MainActor
final class OnlineService {
    let scrobbler: Scrobbler

    /// Tags (and maybe covers) of these songs were rewritten. The page reloads the library itself afterwards
    /// (__fix "saved" / "filled" → loadLibrary), and the cover thumbnails are already cleared.
    var onTagsChanged: (([String]) -> Void)?

    /// The connected ListenBrainz account, for the listener comparison; nil when not connected.
    var listenBrainzUser: String? {
        scrobbler.connected(Scrobbler.LB) ? scrobbler.lbUser() : nil
    }

    var listenBrainzToken: String? {
        let t = scrobbler.lbToken()
        return t.isEmpty ? nil : t
    }

    /// The app version for the scrobbles' client info.
    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    private let bridge: Bridge
    private let library: Library
    /// One look-up at a time, as Android's download executor.
    private let lookups = DispatchQueue(label: "online look-ups", qos: .userInitiated)
    /// "Missing covers & tags" (long, cancellable), as Android's fixer executor.
    private let fixer = DispatchQueue(label: "fill missing", qos: .utility)
    /// Scrobbles and "now playing", in order, as PlaybackService's net executor.
    private let net = DispatchQueue(label: "scrobble", qos: .utility)
    private let fixCancel = Flag()

    // the song being played, for "now playing" and the scrobble (PlaybackService's nowPlayingSent / scrobbled)
    private var songId = ""
    private var songMs = 0
    private var nowPlayingSent = false
    private var scrobbled = false

    init(bridge: Bridge, library: Library) {
        self.bridge = bridge
        self.library = library
        scrobbler = Scrobbler(Store.state, secrets: KeychainSecrets())
        TagFixer.squareJpeg = OnlineService.squareJpeg
        register()
        flushSoon()
    }

    // MARK: playback

    /// Every tick (200 ms) while a song plays. A new song (another id, or the listened time went back) gets
    /// "now playing" once, and is queued and sent once it counts (half of it or four minutes).
    func playing(_ id: String, listenedMs: Int, durationMs: Int) {
        if id != songId || listenedMs < songMs {
            songId = id
            nowPlayingSent = false
            scrobbled = false
        }
        songMs = listenedMs
        let s = scrobbler, v = OnlineService.version
        if !nowPlayingSent {
            nowPlayingSent = true
            if let l = listen(id, listenedMs, durationMs) {
                net.async { if s.any() { s.nowPlaying(l, v) } }
            }
        }
        if !scrobbled && Scrobbler.counts(durationMs, listenedMs) {
            scrobbled = true
            if let l = listen(id, listenedMs, durationMs) {
                net.async {
                    guard s.any() else { return }
                    s.add(l)
                    s.flush(v)
                }
            }
        }
    }

    /// Sends the waiting listens, if any (at start and when the app comes to the foreground).
    func flushSoon() {
        let s = scrobbler, v = OnlineService.version
        net.async {
            if s.any() && s.waiting() > 0 { s.flush(v) }
        }
    }

    /// The song as a listen that started listenedMs ago; nil when it is unknown or has no artist.
    private func listen(_ id: String, _ listenedMs: Int, _ durationMs: Int) -> Scrobbler.Listen? {
        guard let t = library.peek(id), !t.artist.isEmpty else { return nil }
        return Scrobbler.Listen(t.artist, t.displayTitle(), t.album, t.albumArtist, t.trackNo, max(0, durationMs),
                                (now() - listenedMs) / 1000)
    }

    // MARK: bridge

    private func register() {
        let b = bridge, lib = library, s = scrobbler, cancel = fixCancel
        // @Sendable: these run on the background queues
        let fixError: @Sendable (String, String) -> Void = { id, message in
            onMain { b.call("__fix", ["type": "error", "id": id, "message": message]) }
        }

        // Deezer matches for one song: __fix({type:"matches", id, query, matches})
        b.on("lookupTags") { [unowned self] a in
            let id = a.str(0)
            lookups.async {
                guard let t = lib.find(id) else { fixError(id, "Song not found"); return }
                var o = TagFixer.lookup(t)
                o["type"] = "matches"
                let event = o
                onMain { b.call("__fix", event) }
            }
            return nil
        }
        // Writes the chosen tags and cover ({title, artist, album, albumArtist, track, disc, cover: URL or ""})
        b.on("fixTags") { [unowned self] a in
            let id = a.str(0), c = a.json(1) as? [String: Any]
            lookups.async {
                guard let c else { fixError(id, "Could not save the tags"); return }
                if let err = TagFixer.apply(lib, id, c, true) { fixError(id, err); return }
                let cover = !(c["cover"] as? String ?? "").isEmpty
                if cover { CoverSchemeHandler.clearCache() }
                onMain { [weak self] in
                    self?.onTagsChanged?([id])
                    b.call("__fix", ["type": "saved", "id": id])
                }
            }
            return nil
        }
        // Fills in missing covers and tags of many songs: __fix progress, then filled
        b.on("fixMissing") { [unowned self] a in
            let ids = a.strings(0)
            cancel.set(false)
            fixer.async {
                var r = TagFixer.fillMissing(lib, ids, { done, total, name in
                    onMain { b.call("__fix", ["type": "progress", "done": done, "total": total, "name": name]) }
                }, { cancel.get() })
                r["type"] = "filled"
                let event = r, fixed = (r["fixed"] as? Int ?? 0) > 0
                if (r["covers"] as? Int ?? 0) > 0 { CoverSchemeHandler.clearCache() }
                onMain { [weak self] in
                    if fixed { self?.onTagsChanged?(ids) }
                    b.call("__fix", event)
                }
            }
            return nil
        }
        b.on("fixMissingCancel") { _ in cancel.set(true); return nil }

        // LRCLIB: __lyrics({type:"found", id, synced, text} | {type:"none", id, instrumental} | {type:"error", id, message}).
        // Nothing is saved; the page saves them with saveLyrics.
        b.on("findLyrics") { [unowned self] a in
            let id = a.str(0)
            lookups.async {
                var o: [String: Any] = ["id": id]
                do {
                    guard let t = lib.find(id) else { throw Scrobbler.Failure("Song not found") }
                    let q = TagFixer.query(t)
                    let r = try LyricsFinder.find(q[0], q[1], t.album, TagFixer.seconds(t))
                    if let r, r["instrumental"] as? Bool != true {
                        o["type"] = "found"
                        o["synced"] = r["synced"] as? Bool ?? false
                        o["text"] = r["text"] as? String ?? ""
                    } else {
                        o["type"] = "none"
                        o["instrumental"] = r != nil
                    }
                    Logs.i("lyrics for \(id): \(o["type"] as? String ?? "")")
                } catch {
                    Logs.w("findLyrics \(id)", error)
                    o["type"] = "error"
                    o["message"] = "Could not reach the lyrics service. Check your connection."
                }
                let event = o
                onMain { b.call("__lyrics", event) }
            }
            return nil
        }

        // Scrobbling: answers come as __scrobble({type: connected|sent|error, service, …})
        let scrobbleEvent: @Sendable (String, String, String, String) -> Void = { type, service, key, value in
            onMain { b.call("__scrobble", ["type": type, "service": service, key: value]) }
        }
        b.on("getScrobble") { _ in s.json() }
        b.on("connectListenBrainz") { [unowned self] a in
            let token = a.str(0)
            lookups.async {
                do {
                    scrobbleEvent("connected", Scrobbler.LB, "user", try s.connectListenBrainz(token))
                } catch {
                    Logs.w("ListenBrainz connect", error)
                    scrobbleEvent("error", Scrobbler.LB, "message", error.localizedDescription)
                }
            }
            return nil
        }
        b.on("connectLastfm") { [unowned self] a in
            let key = a.str(0), secret = a.str(1), user = a.str(2), password = a.str(3)
            lookups.async {
                do {
                    scrobbleEvent("connected", Scrobbler.LFM, "user", try s.connectLastfm(key, secret, user, password))
                } catch {
                    Logs.w("Last.fm connect", error)
                    scrobbleEvent("error", Scrobbler.LFM, "message", error.localizedDescription)
                }
            }
            return nil
        }
        b.on("disconnectScrobble") { a in s.disconnect(a.str(0)); return nil }
        // Sends the waiting scrobbles now: __scrobble({type:"sent", ok: "true"/"false"}) (a string, as on Android)
        b.on("scrobbleNow") { [unowned self] _ in
            let v = OnlineService.version
            net.async {
                let ok = s.flush(v)
                scrobbleEvent("sent", "", "ok", String(ok))
            }
            return nil
        }
    }

    // MARK: covers

    /// Covers.squareJpeg: decodes a picture, centre-crops it to a square no larger than size, JPEG at 88 %.
    /// Runs on the look-up queues (UIGraphicsImageRenderer works off the main thread).
    nonisolated private static func squareJpeg(_ bytes: [UInt8], _ size: Int) -> [UInt8]? {
        guard let img = UIImage(data: Data(bytes)), let cg = img.cgImage else { return nil }
        let side = min(cg.width, cg.height)
        guard side > 0, let crop = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2,
                                                         width: side, height: side)) else { return nil }
        let out = CGFloat(min(side, size))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: format).image { _ in
            UIImage(cgImage: crop).draw(in: CGRect(x: 0, y: 0, width: out, height: out))
        }
        return square.jpegData(compressionQuality: 0.88).map { [UInt8]($0) }
    }
}

/// Runs page callbacks from the background queues on the main thread, in the order they were sent.
private func onMain(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
}

/// Java's AtomicBoolean, for cancelling "Missing covers & tags".
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}

/// The scrobbling accounts in the Keychain (generic passwords, service "de.mp3player.ios.scrobble", account "lb" /
/// "lfm"). Readable after the first unlock, so listens are queued and sent while the screen is locked; this device
/// only, so they stay out of backups like Android's "scrobble" preferences. Values are cached: only this class
/// changes them.
final class KeychainSecrets: SecretStore, @unchecked Sendable {
    static let service = "de.mp3player.ios.scrobble"

    private let lock = NSLock()
    private var cache: [String: String] = [:]
    /// Keys read (or written) already; a key in here but not in cache has no value.
    private var known = Set<String>()

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeychainSecrets.service,
         kSecAttrAccount as String: key]
    }

    func get(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if known.contains(key) { return cache[key] }
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            let v = (item as? Data).map { String(decoding: $0, as: UTF8.self) }
            cache[key] = v
            known.insert(key)
            return v
        case errSecItemNotFound:
            cache[key] = nil
            known.insert(key)
            return nil
        default:
            // e.g. still locked after a restart: not cached, asked again next time
            Logs.w("keychain: \(key) not readable (\(status))")
            return nil
        }
    }

    func set(_ key: String, _ value: String?) {
        lock.lock(); defer { lock.unlock() }
        SecItemDelete(query(key) as CFDictionary)
        var ok = true
        if let value {
            var q = query(key)
            q[kSecValueData as String] = Data(value.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(q as CFDictionary, nil)
            if status != errSecSuccess {
                ok = false
                Logs.w("keychain: \(key) not saved (\(status))")
            }
        }
        if ok {
            cache[key] = value
            known.insert(key)
        } else {
            cache[key] = nil
            known.remove(key)
        }
    }
}
