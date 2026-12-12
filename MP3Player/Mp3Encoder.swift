// The downloader's MP3 step: YouTube's AAC audio (.m4a) becomes an MP3, as on Android, where yt-dlp runs ffmpeg
// with `-x --audio-format mp3 --audio-quality 0`. iOS cannot start ffmpeg, so the app links LAME itself (the LAME
// target in project.yml) with ffmpeg's settings for that call: VBR quality 0 (lame -V 0), the input's sample rate,
// joint stereo. The first frame holds the Xing/LAME tag (frame count, seek table, encoder delay and padding), which
// the player reads for gapless playback (Mp3Info).
import AVFoundation

enum Mp3Encoder {
    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }

        static let cancelled = Failure(message: "Cancelled")
    }

    /// Frames decoded and encoded at a time; cancelled() is asked in between.
    static let chunk: AVAudioFrameCount = 16384

    /// Converts input to an MP3 at output (replaced if it exists). Blocks: call it from a background queue (not
    /// from a Swift Task: the AVAssetReader route waits for AVFoundation's async loading). progress gets 0…1.
    /// When cancelled() says yes it stops, leaves no file behind and throws Failure.cancelled.
    static func encode(_ input: URL, to output: URL, progress: (Double) -> Void, cancelled: () -> Bool) throws {
        try encode(input, to: output, assetReader: nil, progress: progress, cancelled: cancelled)
    }

    /// assetReader: nil picks the reader by the file; the tests force one or the other.
    static func encode(_ input: URL, to output: URL, assetReader: Bool?, progress: (Double) -> Void,
                       cancelled: () -> Bool) throws {
        let fm = FileManager.default
        // written under another name and moved at the end, so a half-written MP3 never looks finished
        let part = output.deletingLastPathComponent().appendingPathComponent(output.lastPathComponent + ".part")
        try? fm.removeItem(at: part)
        do {
            try convert(input, to: part, assetReader: assetReader, progress: progress, cancelled: cancelled)
            if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
            try fm.moveItem(at: part, to: output)
        } catch {
            try? fm.removeItem(at: part)
            throw error
        }
        progress(1)
    }

    private static func convert(_ input: URL, to part: URL, assetReader: Bool?, progress: (Double) -> Void,
                                cancelled: () -> Bool) throws {
        guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
            throw Failure(message: "Cannot write \(part.lastPathComponent)")
        }
        let fh = try FileHandle(forWritingTo: part)
        defer { try? fh.close() }

        // YouTube's .m4a is fragmented MP4 (DASH: an empty sample table, then moof fragments). AVAudioFile sits on
        // Core Audio's file parser, which may not read those; AVAssetReader (AVFoundation, which plays HLS
        // fragments) does. Everything else, and whatever AVAudioFile cannot open, goes through it too.
        var file: AVAudioFile?
        if assetReader == false {
            file = try AVAudioFile(forReading: input)
        } else if assetReader == nil && !isFragmented(input) {
            file = try? AVAudioFile(forReading: input)
        }
        let lame: Lame
        if let file, file.length > 0 || assetReader == false {
            lame = try fromAudioFile(file, fh, progress, cancelled)
        } else {
            lame = try fromAssetReader(input, fh, progress, cancelled)
        }
        if cancelled() { throw Failure.cancelled }
        try lame.finish()
    }

    private static func fromAudioFile(_ file: AVAudioFile, _ fh: FileHandle, _ progress: (Double) -> Void,
                                      _ cancelled: () -> Bool) throws -> Lame {
        // processingFormat: 32-bit float, one buffer per channel
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let lame = try Lame(rate: Int(format.sampleRate), channels: channels, file: fh)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let data = buffer.floatChannelData else {
            throw Failure(message: "Cannot read the audio")
        }
        let planes: [UnsafePointer<Float>] = (0..<channels).map { UnsafePointer(data[$0]) }
        while file.framePosition < file.length {
            if cancelled() { throw Failure.cancelled }
            try file.read(into: buffer, frameCount: chunk)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            try lame.encode(planar: planes, frames: frames)
            progress(min(0.99, Double(file.framePosition) / Double(file.length)))
        }
        return lame
    }

    private static func fromAssetReader(_ input: URL, _ fh: FileHandle, _ progress: (Double) -> Void,
                                        _ cancelled: () -> Bool) throws -> Lame {
        let asset = AVURLAsset(url: input)
        let (track, seconds) = try audioTrack(asset)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else {
            throw Failure(message: "Cannot read the audio: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var lame: Lame?
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            if cancelled() { throw Failure.cancelled }
            let frames = CMSampleBufferGetNumSamples(buffer)
            guard frames > 0, let format = CMSampleBufferGetFormatDescription(buffer),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let channels = Int(asbd.mChannelsPerFrame)
            guard channels > 0, asbd.mBytesPerFrame == UInt32(4 * channels) else {
                throw Failure(message: "Cannot read the audio (unexpected sample format)")
            }
            let encoder = try lame ?? Lame(rate: Int(asbd.mSampleRate), channels: channels, file: fh)
            lame = encoder
            // copied out, since the block buffer need not be one piece of memory
            let count = frames * channels
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!)
            }
            guard status == noErr else { throw Failure(message: "Cannot read the audio (error \(status))") }
            try samples.withUnsafeBufferPointer { try encoder.encode(interleaved: $0.baseAddress!, frames: frames) }
            let at = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            if seconds > 0 && at.isFinite { progress(min(0.99, max(0, at / seconds))) }
        }
        if reader.status == .failed {
            throw Failure(message: "Cannot read the audio: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        guard let lame else { throw Failure(message: "The file has no audio") }
        return lame
    }

    /// The first audio track and the length in seconds (0 when unknown). AVFoundation only loads them
    /// asynchronously; this call blocks anyway, so it waits.
    private static func audioTrack(_ asset: AVURLAsset) throws -> (AVAssetTrack, Double) {
        final class Box: @unchecked Sendable {
            var result: Result<(AVAssetTrack, Double), Error> = .failure(Failure(message: "The file has no audio"))
        }
        let box = Box()
        let loaded = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                if let track = try await asset.loadTracks(withMediaType: .audio).first {
                    let duration = try await asset.load(.duration).seconds
                    box.result = .success((track, duration.isFinite ? duration : 0))
                }
            } catch {
                box.result = .failure(error)
            }
            loaded.signal()
        }
        loaded.wait()
        return try box.result.get()
    }

    /// Whether the file is fragmented MP4: a moof box among the top-level boxes.
    static func isFragmented(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        var offset: UInt64 = 0
        for _ in 0..<1000 {
            guard (try? fh.seek(toOffset: offset)) != nil, let d = try? fh.read(upToCount: 16), d.count >= 8 else {
                return false
            }
            let b = [UInt8](d)
            if b[4..<8].elementsEqual("moof".utf8) { return true }
            var size = b[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if size == 1 && b.count == 16 { size = b[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
            if size < 8 { return false }    // 0: the box runs to the end of the file
            offset += size
        }
        return false
    }

    /// One LAME encoding session, writing to fh: started with the input's format, fed float samples, finished
    /// with the LAME tag written over the placeholder frame LAME put at the start.
    private final class Lame {
        private let gfp: OpaquePointer
        private let fh: FileHandle
        /// Channels coming in; LAME gets one or two (more are mixed down).
        private let channels: Int
        private var mp3: [UInt8] = []
        private var mixed: [Float] = []

        /// The sample rates an MP3 can have; any other is resampled by LAME.
        private static let mpegRates: Set = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

        init(rate: Int, channels: Int, file: FileHandle) throws {
            guard channels > 0, rate > 0, let g = lame_init() else {
                throw Failure(message: "The MP3 encoder cannot start (\(rate) Hz, \(channels) channels)")
            }
            let mono = channels == 1
            lame_set_num_channels(g, mono ? 1 : 2)
            lame_set_mode(g, mono ? MONO : JOINT_STEREO)
            lame_set_in_samplerate(g, Int32(rate))
            if Lame.mpegRates.contains(rate) { lame_set_out_samplerate(g, Int32(rate)) }
            // ffmpeg's libmp3lame for -q:a 0: LAME's default VBR mode at quality 0
            lame_set_VBR(g, vbr_default)
            lame_set_VBR_quality(g, 0)
            lame_set_bWriteVbrTag(g, 1)
            // the tags are written later (Id3), not by LAME
            lame_set_write_id3tag_automatic(g, 0)
            lame_set_debugf(g, nil)
            if lame_init_params(g) < 0 {
                lame_close(g)
                throw Failure(message: "The MP3 encoder does not take this audio (\(rate) Hz, \(channels) channels)")
            }
            gfp = g
            fh = file
            self.channels = channels
        }

        deinit { lame_close(gfp) }

        /// One buffer per channel (AVAudioFile).
        func encode(planar p: [UnsafePointer<Float>], frames: Int) throws {
            switch channels {
            case 1: try write(frames) { lame_encode_buffer_ieee_float(gfp, p[0], p[0], Int32(frames), $0, $1) }
            case 2: try write(frames) { lame_encode_buffer_ieee_float(gfp, p[0], p[1], Int32(frames), $0, $1) }
            default: try encodeMixed(frames) { c, i in p[c][i] }
            }
        }

        /// The channels' samples one after the other (AVAssetReader).
        func encode(interleaved p: UnsafePointer<Float>, frames: Int) throws {
            switch channels {
            // LAME's interleaved call always takes two channels; mono "interleaved" is just the samples
            case 1: try write(frames) { lame_encode_buffer_ieee_float(gfp, p, p, Int32(frames), $0, $1) }
            case 2: try write(frames) { lame_encode_buffer_interleaved_ieee_float(gfp, p, Int32(frames), $0, $1) }
            default:
                let n = channels
                try encodeMixed(frames) { c, i in p[i * n + c] }
            }
        }

        /// More than two channels (rare: YouTube's AAC is stereo): the first two are left and right, the others go
        /// into both at half level, scaled back so that full scale does not clip.
        private func encodeMixed(_ frames: Int, _ sample: (Int, Int) -> Float) throws {
            let gain = 1 / (1 + 0.5 * Float(channels - 2))
            if mixed.count < 2 * frames { mixed = [Float](repeating: 0, count: 2 * frames) }
            for i in 0..<frames {
                var rest: Float = 0
                for c in 2..<channels { rest += sample(c, i) }
                mixed[2 * i] = (sample(0, i) + 0.5 * rest) * gain
                mixed[2 * i + 1] = (sample(1, i) + 0.5 * rest) * gain
            }
            let m = mixed
            try m.withUnsafeBufferPointer { b in
                try write(frames) { lame_encode_buffer_interleaved_ieee_float(gfp, b.baseAddress!, Int32(frames), $0, $1) }
            }
        }

        /// Runs one LAME call into the MP3 buffer and appends what it produced to the file.
        private func write(_ frames: Int, _ call: (UnsafeMutablePointer<UInt8>, Int32) -> Int32) throws {
            let size = frames * 5 / 4 + 7200       // LAME's worst case for that many samples
            if mp3.count < size { mp3 = [UInt8](repeating: 0, count: size) }
            let n = mp3.withUnsafeMutableBufferPointer { call($0.baseAddress!, Int32($0.count)) }
            if n < 0 { throw Failure(message: "MP3 encoding failed (LAME error \(n))") }
            if n > 0 { try fh.write(contentsOf: mp3[0..<Int(n)]) }
        }

        /// The last frames, then the LAME tag over the first frame.
        func finish() throws {
            try write(0) { lame_encode_flush(gfp, $0, $1) }
            var tag = [UInt8](repeating: 0, count: 2880)        // the largest MP3 frame
            let n = lame_get_lametag_frame(gfp, &tag, tag.count)
            guard n > 0 && n <= tag.count else { throw Failure(message: "MP3 encoding failed (no LAME tag)") }
            try fh.seek(toOffset: 0)
            try fh.write(contentsOf: tag[0..<n])
        }
    }
}
