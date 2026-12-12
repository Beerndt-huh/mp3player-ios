// The library side of the bridge: songs, Recently deleted, tags, lyrics, duplicates, playlists, favourites and
// history (BRIDGE.md, "Library and files" and "Playlists, favourites, stats"). The work itself is in MP3Core,
// ported from the Android app, and the state files have the same names and formats.
import Foundation
import MP3Core

@MainActor
final class LibraryService {
    let lib = Library(musicDir: Store.music, stateDir: Store.state)
    let favourites = Favourites(Store.state)
    let history = History(Store.state)
    let trash = Trash(Store.trash)

    /// A song went to Recently deleted (the player drops it from the queue).
    var onDelete: ((String) -> Void)?
    /// A song's tags (title, artist, cover …) were edited
    var onEdited: ((String) -> Void)?
    /// How often a song was played (StatsService), for the song details.
    var plays: (String) -> Int = { _ in 0 }

    private let bridge: Bridge
    /// Scans and other slow file work, one at a time (as Android's scanner executor).
    private let scanner = DispatchQueue(label: "library", qos: .userInitiated)
    private let art = DispatchQueue(label: "cover colour", qos: .utility)
    private var counts: (songs: Int, bytes: Int64, albums: Int, artists: Int) = (0, 0, 0, 0)

    init(bridge: Bridge) {
        self.bridge = bridge
        register()
        let lib = lib, trash = trash
        scanner.async {
            // deleted songs older than 30 days go for good (their play counts stay: listening stats come later)
            let gone = trash.purge(now(), false)
            if !gone.isEmpty { Logs.i("trash: \(gone.count) old songs deleted for good") }
            lib.scan()
        }
    }

    /// Title, artist and album for the lock screen; nil while the song is not known yet.
    func describe(_ id: String) -> (title: String, artist: String, album: String)? {
        lib.peek(id).map { ($0.displayTitle(), $0.artist, $0.album) }
    }

    func libraryCounts() -> (songs: Int, bytes: Int64, albums: Int, artists: Int) { counts }

    /// A song was listened to long enough (the player says so).
    func played(_ id: String) {
        scanner.async { [history] in history.played(id) }
    }

    // MARK: bridge

    private func register() {
        let b = bridge, lib = lib

        b.on("loadLibrary") { [unowned self] _ in loadLibrary(); return nil }
        b.on("deleteTrack") { [unowned self] a in deleteTrack(a.str(0)) }
        b.on("undoDelete") { [unowned self] a in
            var n = 0
            for id in a.strings(0) {
                if let e = trash.newest(id), let key = e["key"] as? String, restore(key) { n += 1 }
            }
            if n > 0 { lib.scan() }
            return n
        }
        b.on("getTrash") { [unowned self] _ in json(trash.list()) }
        b.on("restoreTrash") { [unowned self] a in
            let ok = restore(a.str(0))
            if ok { lib.scan() }
            return ok
        }
        b.on("emptyTrash") { [unowned self] _ in _ = trash.purge(now(), true); return nil }

        b.on("songDetails") { [unowned self] a in songDetails(a.str(0)) }
        b.on("editTags") { [unowned self] a in
            guard let c = a.json(1) as? [String: Any] else { return "Could not save the tags" }
            defer { onEdited?(a.str(0)) }
            return lib.setTags(a.str(0), c, nil, true) ?? ""
        }
        b.on("editTagsMany") { [unowned self] a in
            guard let list = a.json(0) as? [Any] else { return "{\"saved\":0,\"errors\":[\"Could not save the tags\"]}" }
            defer { list.compactMap { ($0 as? [String: Any])?["id"] as? String }.forEach { onEdited?($0) } }
            return lib.editTagsMany(list).json()
        }
        b.on("getLyrics") { a in lib.lyrics(a.str(0)) }
        b.on("saveLyrics") { a in lib.saveLyrics(a.str(0), a.str(1)) ?? "" }
        b.on("findDuplicates") { [unowned self] _ in findDuplicates(); return nil }

        b.on("getPlaylists") { _ in lib.playlistsJson() }
        b.on("savePlaylists") { a in
            guard a.json(0) is [Any] else { throw BridgeError(message: "not a playlist list") }
            lib.savePlaylists(a.str(0))
            return nil
        }
        b.on("getFavourites") { [unowned self] _ in favourites.json() }
        b.on("setFavourite") { [unowned self] a in favourites.set(a.str(0), a.bool(1)); return nil }
        b.on("getHistory") { [unowned self] _ in history.json() }

        b.on("clearCoverCache") { _ in CoverSchemeHandler.clearCache(); return nil }
        b.on("coverColor") { [unowned self] a in
            let id = a.str(0)
            art.async {
                let c = CoverSchemeHandler.color(id)
                Task { @MainActor in
                    if let c { b.call("__coverColor", id, Int(c[0].rounded()), Double(c[1])) }
                    else { b.call("__coverColor", id, -1, 0) }
                }
            }
            return nil
        }
    }

    // MARK: work

    /// Scans in the background, then window.__nativeLibrary(list) (the fields as on Android).
    private func loadLibrary() {
        let lib = lib
        scanner.async {
            let tracks = lib.scan()
            var list: [[String: Any]] = []
            list.reserveCapacity(tracks.count)
            var bytes: Int64 = 0
            for t in tracks {
                var o: [String: Any] = [
                    "id": t.id, "name": t.id, "size": t.size, "title": t.title, "artist": t.artist,
                    "album": t.album, "albumArtist": t.albumArtist, "track": t.trackNo, "disc": t.discNo,
                    "added": t.modified, "cover": t.hasCover,
                ]
                if t.year > 0 { o["year"] = t.year }
                if !t.genre.isEmpty { o["genre"] = t.genre }
                if t.bitrate > 0 { o["bitrate"] = t.bitrate }
                list.append(o)
                bytes += Int64(t.size)
            }
            // covers: each song's own file first, then the rest of its album
            let albums = lib.albums()
            var map: [String: CoverSchemeHandler.Album] = [:]
            for a in albums {
                let files = a.tracks.map(\.file)
                for t in a.tracks {
                    map[t.id] = .init(key: a.id, files: [t.file] + files.filter { $0 != t.file })
                }
            }
            CoverSchemeHandler.setAlbums(map)
            let c = (songs: tracks.count, bytes: bytes, albums: albums.count, artists: lib.artists().count)
            Task { @MainActor [weak self] in
                self?.counts = c
                self?.bridge.call("__nativeLibrary", list)
            }
        }
    }

    /// Moves the song to Recently deleted with what Undo needs to put it back: like, last play, playlist positions.
    private func deleteTrack(_ raw: String) -> Bool {
        let name = URL(fileURLWithPath: raw).lastPathComponent
        let f = Store.song(name)
        var at: [[String: Any]] = []
        for case let p as [String: Any] in lib.playlists() {
            for (j, item) in ((p["items"] as? [Any]) ?? []).enumerated() where item as? String == name {
                at.append(["id": p["id"] as? String ?? "", "pos": j])
            }
        }
        let g = Id3.read(f)
        let extra: [String: Any] = [
            "fav": favourites.list().contains(name), "played": history.time(name), "playlists": at,
            "title": g.title, "artist": g.artist,
        ]
        let ok = trash.put(f, now(), extra) != nil
        if ok {
            lib.forget(name)
            favourites.set(name, false)
            history.forget(name)
            onDelete?(name)
        }
        Logs.i("delete \(name): \(ok ? "moved to the trash" : "failed")")
        return ok
    }

    /// Moves a trash entry back and puts back its like, last play and playlist positions.
    private func restore(_ key: String) -> Bool {
        do {
            guard let e = try trash.restore(key, Store.music) else { return false }
            let id = e["id"] as? String ?? ""
            if (e["fav"] as? Bool) == true { favourites.set(id, true) }
            if let t = (e["played"] as? NSNumber)?.intValue, t > 0 { history.putBack(id, t) }
            if let marks = e["playlists"] as? [[String: Any]], !marks.isEmpty {
                var lists = lib.playlists()
                for m in marks {
                    for j in lists.indices {
                        guard var p = lists[j] as? [String: Any], p["id"] as? String == m["id"] as? String else { continue }
                        p["items"] = Trash.insertAt(p["items"] as? [Any] ?? [], id, (m["pos"] as? NSNumber)?.intValue ?? 0)
                        lists[j] = p
                    }
                }
                lib.savePlaylists(json(lists))
            }
            Logs.i("restored \(id) from the trash")
            return true
        } catch {
            Logs.w("restore \(key)", error)
            return false
        }
    }

    /// Audio format, file, last play and comment of a song, for the details sheet.
    private func songDetails(_ raw: String) -> String {
        guard let t = lib.find(URL(fileURLWithPath: raw).lastPathComponent) else { return "{}" }
        let m = Mp3Info.read(t.file)
        let g = Id3.read(t.file)
        var o: [String: Any] = [
            "file": t.id, "size": t.size, "modified": t.modified, "bitrate": m.bitrate, "sampleRate": m.sampleRate,
            "channels": m.channels, "ms": m.ms, "vbr": m.vbr,
            "plays": plays(t.id),
            "lastPlayed": history.time(t.id), "comment": g.comment,
        ]
        if !t.rgTrack.isNaN { o["rgTrack"] = t.rgTrack }
        if !t.rgAlbum.isNaN { o["rgAlbum"] = t.rgAlbum }
        return json(o)
    }

    /// Songs that are in the library twice: window.__nativeDuplicates([{title, artist, identical, files}]).
    private func findDuplicates() {
        let lib = lib
        scanner.async {
            let groups = Duplicates.find(lib.scan()).map { g -> [String: Any] in
                ["title": g.title, "artist": g.artist, "identical": g.identical, "files": g.tracks.map(\.id)]
            }
            Task { @MainActor [weak self] in self?.bridge.call("__nativeDuplicates", groups) }
        }
    }
}

/// Milliseconds since 1970, as Java's System.currentTimeMillis().
func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
