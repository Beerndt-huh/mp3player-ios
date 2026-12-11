// Skip silence: finds the quiet stretches of a song, so the player can leave them out when it schedules the song.
// Same rules as Android's player (Media3's SilenceSkippingAudioProcessor): a frame is silent when every channel is
// below 1024/32768; a stretch of at least 150 ms is cut down to 20 ms of quiet at each of its edges.
import Foundation

public enum Silence {
    public static let threshold: Float = 1024.0 / 32768.0
    public static let minimumMs = 150.0
    public static let paddingMs = 20.0

    /// Fed with the decoded song in order; `cuts()` then answers the frame ranges to leave out.
    public final class Finder {
        private let channels: Int
        private let minimum: Int64
        private let padding: Int64
        private var frame: Int64 = 0
        private var quietSince: Int64? = 0
        private var found: [Range<Int64>] = []

        public init(sampleRate: Double, channels: Int) {
            self.channels = max(1, channels)
            minimum = Int64(sampleRate * Silence.minimumMs / 1000)
            padding = Int64(sampleRate * Silence.paddingMs / 1000)
        }

        /// Adds `frames` frames of interleaved samples (-1...1).
        public func add(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
            var i = 0
            for _ in 0..<frames {
                var loud = false
                for c in 0..<channels where abs(samples[i + c]) >= Silence.threshold { loud = true }
                i += channels
                if loud {
                    if let s = quietSince { close(s, frame) }
                    quietSince = nil
                } else if quietSince == nil {
                    quietSince = frame
                }
                frame += 1
            }
        }

        /// Adds frames given as one array per channel (as AVAudioPCMBuffer.floatChannelData holds them).
        public func add(channelData: [UnsafePointer<Float>], frames: Int) {
            for f in 0..<frames {
                var loud = false
                for c in channelData where abs(c[f]) >= Silence.threshold { loud = true }
                if loud {
                    if let s = quietSince { close(s, frame) }
                    quietSince = nil
                } else if quietSince == nil {
                    quietSince = frame
                }
                frame += 1
            }
        }

        /// The ranges to cut, in order; a quiet end of the song counts too.
        public func cuts() -> [Range<Int64>] {
            var out = found
            if let s = quietSince, frame - s >= minimum, frame - s > 2 * padding {
                out.append((s + padding)..<(frame - padding))
            }
            return out
        }

        private func close(_ start: Int64, _ end: Int64) {
            guard end - start >= minimum, end - start > 2 * padding else { return }
            found.append((start + padding)..<(end - padding))
        }
    }

    /// The parts of `start..<end` that play, without the cuts (which must be in order and not overlap).
    public static func pieces(_ start: Int64, _ end: Int64, cutting cuts: [Range<Int64>]) -> [Range<Int64>] {
        guard end > start else { return [] }
        var out: [Range<Int64>] = []
        var at = start
        for c in cuts where c.upperBound > at && c.lowerBound < end {
            if c.lowerBound > at { out.append(at..<c.lowerBound) }
            at = max(at, c.upperBound)
        }
        if at < end { out.append(at..<end) }
        return out
    }
}
