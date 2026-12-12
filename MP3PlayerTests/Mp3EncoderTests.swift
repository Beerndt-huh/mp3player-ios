// Mp3Encoder in the simulator: Apple's AAC decoding, LAME, and the LAME tag that Mp3Info reads for gapless playback.
// The test audio is a sine: written as AAC by AVAudioFile (a plain .m4a), or the fragmented MP4 YouTube serves
// (DASH), embedded below.
import AVFoundation
import MP3Core
import XCTest
@testable import MP3Player

final class Mp3EncoderTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A plain .m4a: AVAudioFile reads it.
    func testAacToMp3() throws {
        let m4a = try sine("sine.m4a", seconds: 3, rate: 44100, channels: 2)
        XCTAssertFalse(Mp3Encoder.isFragmented(m4a))
        let mp3 = dir.appendingPathComponent("sine.mp3")
        var steps: [Double] = []
        try Mp3Encoder.encode(m4a, to: mp3, progress: { steps.append($0) }, cancelled: { false })
        XCTAssertGreaterThan(steps.count, 2)
        XCTAssertEqual(steps, steps.sorted(), "progress only goes up")
        XCTAssertEqual(steps.last, 1)
        try check(mp3, seconds: 3, rate: 44100, channels: 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["sine.m4a", "sine.mp3"])
    }

    /// The same file through AVAssetReader, the route for fragmented files.
    func testAacToMp3WithAssetReader() throws {
        let m4a = try sine("sine.m4a", seconds: 3, rate: 44100, channels: 2)
        let mp3 = dir.appendingPathComponent("sine.mp3")
        try Mp3Encoder.encode(m4a, to: mp3, assetReader: true, progress: { _ in }, cancelled: { false })
        try check(mp3, seconds: 3, rate: 44100, channels: 2)
    }

    func testMono48k() throws {
        let m4a = try sine("mono.m4a", seconds: 2, rate: 48000, channels: 1)
        let mp3 = dir.appendingPathComponent("mono.mp3")
        try Mp3Encoder.encode(m4a, to: mp3, progress: { _ in }, cancelled: { false })
        try check(mp3, seconds: 2, rate: 48000, channels: 1)
    }

    /// YouTube's kind of file: fragmented MP4 with an empty sample table (made with ffmpeg's dash flags: 1 s of
    /// stereo sine, AAC-LC 44.1 kHz). It has no edit list, so the AAC encoder's 1024 priming samples count, as with
    /// ffmpeg on Android: about 1.023 s.
    func testFragmentedM4a() throws {
        let m4a = dir.appendingPathComponent("dash.m4a")
        try XCTUnwrap(Data(base64Encoded: Self.dash, options: .ignoreUnknownCharacters)).write(to: m4a)
        XCTAssertTrue(Mp3Encoder.isFragmented(m4a))
        // for the record: what AVAudioFile alone would make of it (the encoder takes AVAssetReader here)
        if let f = try? AVAudioFile(forReading: m4a) {
            print("avaudiofile: \(f.length) frames of the fragmented file")
        } else {
            print("avaudiofile: cannot open the fragmented file")
        }
        let mp3 = dir.appendingPathComponent("dash.mp3")
        try Mp3Encoder.encode(m4a, to: mp3, progress: { _ in }, cancelled: { false })
        try check(mp3, seconds: 1, rate: 44100, channels: 2)
    }

    func testCancel() throws {
        let m4a = try sine("sine.m4a", seconds: 3, rate: 44100, channels: 2)
        let mp3 = dir.appendingPathComponent("sine.mp3")
        for assetReader in [false, true] {
            for after in [0, 2] {
                var asked = 0
                XCTAssertThrowsError(try Mp3Encoder.encode(m4a, to: mp3, assetReader: assetReader, progress: { _ in },
                                                           cancelled: { asked += 1; return asked > after })) {
                    XCTAssertEqual($0 as? Mp3Encoder.Failure, .cancelled)
                }
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["sine.m4a"],
                               "no MP3 and no .part left (asset reader \(assetReader), cancelled after \(after))")
            }
        }
    }

    // MARK: - helpers

    /// A sine (440 Hz left, 660 Hz right) as AAC in an .m4a, written by Apple's encoder.
    private func sine(_ name: String, seconds: Double, rate: Double, channels: Int) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: channels]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for c in 0..<channels {
            let p = buffer.floatChannelData![c], hz = 440 * Double(c + 2) / 2
            for i in 0..<Int(frames) { p[i] = Float(0.5 * sin(2 * .pi * hz * Double(i) / rate)) }
        }
        try file.write(from: buffer)
        return url      // AVAudioFile finishes the file when it goes away, at the end of this function
    }

    /// The MP3 opens with Apple's decoder, lasts as long as the input (within 50 ms), and carries the LAME tag the
    /// player needs for gapless playback.
    private func check(_ mp3: URL, seconds: Double, rate: Int, channels: Int) throws {
        let file = try AVAudioFile(forReading: mp3)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        let info = Mp3Info.read(mp3)
        let playable = Double(info.playableSamples) / Double(max(1, info.sampleRate))
        print("---- \(mp3.lastPathComponent)")
        print("avaudiofile: \(file.length) frames, \(duration) s, \(file.fileFormat.sampleRate) Hz")
        print("info: \(info.sampleRate) Hz, \(info.channels) ch, \(info.bitrate) kbps, vbr \(info.vbr), gapless \(info.hasGapless), delay \(info.encoderDelay), padding \(info.encoderPadding), \(playable) s")
        XCTAssertEqual(duration, seconds, accuracy: 0.05)
        XCTAssertEqual(Int(file.fileFormat.sampleRate), rate)
        XCTAssertEqual(Int(file.fileFormat.channelCount), channels)
        XCTAssertTrue(info.hasGapless, "LAME tag")
        XCTAssertTrue((500...1200).contains(info.encoderDelay), "encoder delay \(info.encoderDelay)")   // LAME: 576
        XCTAssertTrue((0..<2304).contains(info.encoderPadding), "padding \(info.encoderPadding)")
        XCTAssertTrue(info.vbr, "VBR (Xing)")
        XCTAssertEqual(info.sampleRate, rate)
        XCTAssertEqual(info.channels, channels)
        XCTAssertEqual(playable, seconds, accuracy: 0.05)
    }

    static let dash = """
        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
        PXj7zVgAACXnnjzqXROofuIworqibIr24A==
        """
}
