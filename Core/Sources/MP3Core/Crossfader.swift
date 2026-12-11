// Port of Crossfader.java (the pure parts only; the fade itself drives ExoPlayer instances and belongs to the
// app's engine on iOS).
// Crossfade between songs: shortly before a song ends the next one starts on a second player, the volumes cross
// (equal power), and when the old song is over the second player takes over. There is no seek at the hand-over, so
// nothing jumps. Songs of the same album that follow each other stay gapless (live albums, DJ mixes); any user
// action during a fade (pause, seek, skip, editing the queue, shuffle, repeat, speed) cancels it. A fade is not
// started when there is no next song, with repeat-one, or when something forbids it (sleep timer about to stop,
// "stop after this song", an A-B loop).
// The Android player checks `due` every WATCH_MS while music plays, and during a fade sets the volumes every TICK_MS
// from `volumes(elapsed / length)`, length being `left(...)` at the start; the new song's volume is
// `volumes[1] * its normalisation gain * the sleep timer factor`.
import Foundation

public enum Crossfader {

    public static let WATCH_MS = 200, TICK_MS = 40, MIN_LEFT_MS = 600
    /// ExoPlayer's C.TIME_UNSET: the length is not known (yet).
    public static let TIME_UNSET = Int.min + 1

    /// [out, in] volumes at fade progress p (0..1): equal power, so the sum sounds about as loud throughout.
    public static func volumes(_ p: Double) -> [Float] {
        let p = max(0, min(1, p))
        return [Float(cos(p * Double.pi / 2)), Float(sin(p * Double.pi / 2))]
    }

    /// Whether to start a fade now: real time left (position / speed) within the fade length, enough left to make
    /// it worth it, and the song at least three fades long (short interludes are not faded).
    public static func due(_ durationMs: Int, _ positionMs: Int, _ speed: Float, _ fadeMs: Int) -> Bool {
        if fadeMs <= 0 || durationMs <= 0 || durationMs == TIME_UNSET || speed <= 0 { return false }
        if durationMs < 3 &* fadeMs { return false }
        let left = javaLong(Float(durationMs &- positionMs) / speed)
        return left <= fadeMs && left >= MIN_LEFT_MS
    }

    /// Real time left of the playing song in ms (the fade length when a fade starts); speed <= 0 counts as 1.
    public static func left(_ durationMs: Int, _ positionMs: Int, _ speed: Float) -> Int {
        javaLong(Float(durationMs &- positionMs) / (speed <= 0 ? 1 : speed))
    }

    /// Whether two songs are next to each other on one album, so they stay gapless instead of fading
    /// (PlaybackService.FadeHost.sameAlbum on Android): only when the "albumGapless" setting is on, and both songs
    /// known with the same non-empty album. a, b: the songs (Library.peek), nil when unknown.
    public static func sameAlbum(_ a: Library.Track?, _ b: Library.Track?, _ albumGapless: Bool) -> Bool {
        guard albumGapless, let x = a, let y = b else { return false }
        return !x.album.isEmpty && x.albumKey() == y.albumKey()
    }

    /// Java's (long) cast of a float: NaN is 0, out of range clamps.
    private static func javaLong(_ f: Float) -> Int {
        if f.isNaN { return 0 }
        if f >= 9.223372036854775807e18 { return Int.max }
        if f <= -9.223372036854775808e18 { return Int.min }
        return Int(f)
    }
}
