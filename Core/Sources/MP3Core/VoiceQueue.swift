// What to play for a voice command (Siri and Shortcuts on iOS; Android does the same in PlaybackService.voiceQueue
// for Android Auto and the assistant). The words are matched by Library.search.
import Foundation

public enum VoiceQueue {
    public struct Queue: Equatable {
        /// artist, title, album, any (everything, or a few words of anything)
        public let kind: String
        public let ids: [String]
        public let start: Int
    }

    /// The songs for "play <query>", or nil when nothing matches (then nothing should change).
    /// An artist's songs come most played first; for "some music" (no query) the queue starts at a random song.
    public static func make(_ lib: Library, _ query: String?, plays: (String) -> Int,
                            random: (Int) -> Int = { Int.random(in: 0..<$0) }) -> Queue? {
        let r = lib.search(query, "", "", "")
        if r.tracks.isEmpty { return nil }
        let list = r.kind == "artist" ? mostPlayedFirst(r.tracks, plays) : r.tracks
        let anything = SongMatcher.norm(query).isEmpty
        return Queue(kind: r.kind, ids: list.map(\.id), start: anything ? random(list.count) : 0)
    }

    /// Songs ordered by how often they were played, ties by title (as on Android).
    public static func mostPlayedFirst(_ tracks: [Library.Track], _ plays: (String) -> Int) -> [Library.Track] {
        let counts = Dictionary(tracks.map { ($0.id, plays($0.id)) }, uniquingKeysWith: { a, _ in a })
        return tracks.sorted { a, b in
            let pa = counts[a.id] ?? 0, pb = counts[b.id] ?? 0
            if pa != pb { return pa > pb }
            return a.displayTitle().lowercased() < b.displayTitle().lowercased()
        }
    }

    /// Names that fit what was said or typed, for picking an artist or album: whole words first, then parts.
    public static func names<T>(_ items: [T], _ text: String, name: (T) -> String) -> [T] {
        let q = SongMatcher.norm(text)
        if q.isEmpty { return items }
        let exact = items.filter { SongMatcher.norm(name($0)) == q }
        let part = items.filter { item in
            let n = SongMatcher.norm(name(item))
            return n != q && n.contains(q)
        }
        return exact + part
    }
}
