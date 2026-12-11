// Port of AudioFxTest.java, plus tests of the settings file and info() (iOS only).
import XCTest
@testable import MP3Core

final class AudioFxTests: XCTestCase {

    private func assertArrayEquals(_ want: [Double], _ got: [Double], _ delta: Double,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(want.count, got.count, file: file, line: line)
        for (a, b) in zip(want, got) { XCTAssertEqual(a, b, accuracy: delta, file: file, line: line) }
    }

    func testPresetsMapOntoTheUsualFiveBandsExactly() {
        let five = [60, 230, 910, 3600, 14000]
        assertArrayEquals([4, 2, -1, 2, 4], AudioFx.presetBands("rock", five), 1e-9)
        assertArrayEquals([0, 0, 0, 0, 0], AudioFx.presetBands("nonsense", five), 1e-9)
    }

    func testPresetsAreInterpolatedForOtherBandLayouts() {
        // a ten-band equalizer: below 60 Hz and above 14 kHz the curve stays flat
        let ten = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        let bass = AudioFx.presetBands("bass", ten)
        XCTAssertEqual(6, bass[0], accuracy: 1e-9)
        XCTAssertEqual(6, bass[1], accuracy: 0.5)                     // just above 60 Hz
        XCTAssertEqual(4, bass[3], accuracy: 0.5)                     // ~230 Hz
        XCTAssertEqual(0, bass[9], accuracy: 1e-9)
        for i in 1..<bass.count { XCTAssertEqual(true, bass[i] <= bass[i - 1], "falls monotonically") }
        for v in bass { XCTAssertEqual(0, (v * 2).truncatingRemainder(dividingBy: 1), accuracy: 1e-9, "half-dB steps") }
        // halfway between 230 and 910 Hz on a log scale lies at 457 Hz
        XCTAssertEqual(2, AudioFx.curveAt(AudioFx.PRESETS["bass"]!, (230.0 * 910.0).squareRoot()), accuracy: 1e-9)
    }

    func testSettingsAreCleanedUp() throws {
        let s = AudioFx.parse("{\"eq\":true,\"preset\":\"warp\",\"bands\":[3,-40,99,\"x\"],\"bass\":500,"
            + "\"crossfade\":30,\"norm\":\"loud\",\"evil\":1}")
        XCTAssertEqual(true, s["eq"] as? Bool)
        XCTAssertEqual("flat", s["preset"] as? String)
        XCTAssertEqual("[3,-15,15,0]", Library.jsonText(s["bands"]!)!.replacingOccurrences(of: ".0", with: ""))
        XCTAssertEqual(100, s["bass"] as? Int)
        XCTAssertEqual(12, s["crossfade"] as? Int)
        XCTAssertEqual("off", s["norm"] as? String)
        XCTAssertEqual(true, s["albumGapless"] as? Bool)
        XCTAssertEqual(false, s["evil"] != nil)
        XCTAssertEqual(false, s["skipSilence"] as? Bool)
        XCTAssertEqual(true, s["resumeLong"] as? Bool, "long songs continue by default")
        XCTAssertEqual(true, s["smartShuffle"] as? Bool, "smart shuffle on by default")
        XCTAssertEqual(false, s["resumeOnConnect"] as? Bool, "no playing on connect unless asked")
        XCTAssertEqual(true, AudioFx.parse("{\"resumeOnConnect\":true}")["resumeOnConnect"] as? Bool)
        XCTAssertEqual(false, AudioFx.parse("not json")["eq"] as? Bool)
        XCTAssertEqual(false, AudioFx.parse(nil)["eq"] as? Bool)
    }

    func testCustomBandsAndMillibels() throws {
        let s = AudioFx.parse("{\"preset\":\"custom\",\"bands\":[1.5,-2]}")
        assertArrayEquals([1.5, -2, 0], AudioFx.wantedBands(s, [60, 900, 9000]), 1e-9)
        assertArrayEquals([-4, 3], AudioFx.wantedBands(AudioFx.parse("{\"preset\":\"speech\"}"), [60, 910]), 1e-9)
        XCTAssertEqual(150, AudioFx.toMillibel(1.5, -1500, 1500))
        XCTAssertEqual(-1200, AudioFx.toMillibel(-15, -1200, 1200))
    }

    // ------------------------------------------------------------ iOS only

    func testSettingsFileKeepsTheAndroidShape() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AudioFxTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fx = AudioFx(dir)
        XCTAssertEqual("flat", fx.load()["preset"] as? String, "no file: the defaults")
        fx.save("{\"eq\":true,\"preset\":\"rock\",\"crossfade\":5,\"evil\":1}")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fx.file)) as? [String: Any])
        XCTAssertEqual("audio.json", fx.file.lastPathComponent)
        let inner = try XCTUnwrap(o["fx"] as? String, "the settings are a JSON string under \"fx\"")
        XCTAssertEqual("rock", AudioFx.parse(inner)["preset"] as? String)
        XCTAssertEqual(false, inner.contains("evil"))
        let back = AudioFx(dir).load()
        XCTAssertEqual(true, back["eq"] as? Bool)
        XCTAssertEqual(5, Library.optInt(back, "crossfade", 0))
    }

    func testInfoDescribesTheEqualizer() throws {
        let i = AudioFx.info(centers: AudioFx.iosCenters, minDb: -12, maxDb: 12, available: true, bass: false)
        XCTAssertEqual(true, i["available"] as? Bool)
        XCTAssertEqual(false, i["bass"] as? Bool)
        XCTAssertEqual(AudioFx.iosCenters, i["bands"] as? [Int])
        XCTAssertEqual(-12, i["min"] as? Double)
        XCTAssertEqual(12, i["max"] as? Double)
        XCTAssertEqual(AudioFx.PRESET_NAMES, i["presets"] as? [String])
        let curves = try XCTUnwrap(i["curves"] as? [String: Any])
        XCTAssertEqual(AudioFx.PRESET_NAMES.count, curves.count)
        XCTAssertEqual(AudioFx.presetBands("rock", AudioFx.iosCenters), curves["rock"] as? [Double])
        XCTAssertNotNil(Library.jsonText(i), "JSON for the page")
        XCTAssertEqual(Set(AudioFx.PRESET_NAMES), Set(AudioFx.PRESETS.keys))
    }
}
