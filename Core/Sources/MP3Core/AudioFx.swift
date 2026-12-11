// Port of AudioFx.java (the settings; the Android `Engine` on android.media.audiofx is not ported, the iOS app builds
// its own on AVAudioEngine and describes it for the page with `info(...)`).
// Sound settings (equalizer, bass boost, crossfade, volume normalisation): one JSON object, written by the page through
// the bridge and applied by the player:
//   {eq: bool, preset: "flat" | … | "custom", bands: [dB per device band], bass: 0..100,
//    crossfade: seconds (0 = off), albumGapless: bool, norm: "off" | "track" | "album",
//    skipSilence: bool, resumeLong: bool (continue songs over 20 minutes where they were left),
//    smartShuffle: bool (see SmartShuffle), resumeOnConnect: bool (play when headphones, a Bluetooth speaker or a car
//    connect while the player is open)}
// Android keeps it in the SharedPreferences file "audio" under the key "fx", as the JSON object written as a string;
// here the same key and string value live in `<dir>/audio.json` ({"fx": "{\"eq\":false,…}"}), so a backup carries
// the settings over. Settings objects are `[String: Any]` (org.json's JSONObject).
import Foundation

public final class AudioFx: @unchecked Sendable {

    public static let PREFS = "audio"
    static let KEY = "fx"

    /// Reference frequencies (Hz) the preset curves are given at; device bands are interpolated from them.
    public static let REF_HZ = [60, 230, 910, 3600, 14000]
    /// The preset names in the order the page shows them (Java's LinkedHashMap order).
    public static let PRESET_NAMES = ["flat", "bass", "treble", "vocal", "rock", "pop", "jazz", "classical",
                                      "electronic", "speech", "loudness"]
    /// Preset curves in dB at `REF_HZ`; see `PRESET_NAMES` for the order.
    public static let PRESETS: [String: [Double]] = [
        "flat": [0, 0, 0, 0, 0],
        "bass": [6, 4, 0, 0, 0],
        "treble": [0, 0, 0, 3, 6],
        "vocal": [-2, 0, 3, 3, 0],
        "rock": [4, 2, -1, 2, 4],
        "pop": [-1, 2, 4, 2, -1],
        "jazz": [3, 1, -1, 1, 3],
        "classical": [3, 2, -1, 2, 3],
        "electronic": [5, 3, 0, 2, 4],
        "speech": [-4, -1, 3, 3, -2],
        "loudness": [5, 1, 0, 1, 4],
    ]

    /// The iOS equalizer: ten fixed bands (centre frequencies in Hz), each ±12 dB (`IOS_MIN_DB` … `IOS_MAX_DB`).
    public static let iosCenters = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let IOS_MIN_DB = -12.0, IOS_MAX_DB = 12.0

    /// The preferences file: a JSON object of key → value, like SharedPreferences.getAll().
    public let file: URL
    /// Serialises load / save (SharedPreferences is thread-safe on Android).
    private let lock = NSRecursiveLock()

    /// dir: the folder for the preferences file (created when the settings are first saved).
    public init(_ dir: URL) {
        file = dir.appendingPathComponent(AudioFx.PREFS + ".json", isDirectory: false)
    }

    // ------------------------------------------------------------ settings

    public static func defaults() -> [String: Any] {
        ["eq": false, "preset": "flat", "bands": [Double](), "bass": 0, "crossfade": 0, "albumGapless": true,
         "norm": "off", "skipSilence": false, "resumeLong": true, "smartShuffle": true, "resumeOnConnect": false]
    }

    /// Stored settings merged over the defaults (unknown keys dropped, values clamped).
    public static func parse(_ json: String?) -> [String: Any] {
        var d = defaults()
        do {
            let text = json == nil || json!.isEmpty ? "{}" : json!
            guard let o = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw Id3.IOError("not a JSON object")
            }
            d["eq"] = Library.optBoolean(o, "eq", false)
            let preset = Library.optString(o, "preset", "flat")
            d["preset"] = PRESETS[preset] != nil || preset == "custom" ? preset : "flat"
            var clean: [Double] = []
            if let bands = o["bands"] as? [Any] {
                for i in 0..<min(bands.count, 32) { clean.append(clamp(optDouble(bands, i, 0), -15, 15)) }
            }
            d["bands"] = clean
            d["bass"] = Int(clamp(Double(Library.optInt(o, "bass", 0)), 0, 100))
            d["crossfade"] = Int(clamp(Double(Library.optInt(o, "crossfade", 0)), 0, 12))
            d["albumGapless"] = Library.optBoolean(o, "albumGapless", true)
            let norm = Library.optString(o, "norm", "off")
            d["norm"] = norm == "track" || norm == "album" ? norm : "off"
            d["skipSilence"] = Library.optBoolean(o, "skipSilence", false)
            d["resumeLong"] = Library.optBoolean(o, "resumeLong", true)
            d["smartShuffle"] = Library.optBoolean(o, "smartShuffle", true)
            d["resumeOnConnect"] = Library.optBoolean(o, "resumeOnConnect", false)
        } catch {
            Logs.w("sound settings unreadable", error)
        }
        return d
    }

    public func load() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        do {
            return AudioFx.parse(try Favourites.getString(file, AudioFx.KEY, ""))
        } catch {
            Logs.w("sound settings unreadable", error)
            return AudioFx.parse("")
        }
    }

    public func save(_ json: String?) {
        lock.lock()
        defer { lock.unlock() }
        Favourites.putString(file, AudioFx.KEY, Library.jsonText(AudioFx.parse(json)) ?? "{}")
    }

    public static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        v.isNaN ? lo : max(lo, min(hi, v))
    }

    // ------------------------------------------------------------ preset curves

    /// The gain (dB) of a curve given at `REF_HZ` for a band centred at hz: linear on a log-frequency axis between
    /// the reference points, flat beyond the first and last one.
    public static func curveAt(_ curve: [Double], _ hz: Double) -> Double {
        if hz <= Double(REF_HZ[0]) { return curve[0] }
        let n = REF_HZ.count
        if hz >= Double(REF_HZ[n - 1]) { return curve[n - 1] }
        for i in 1..<n where hz <= Double(REF_HZ[i]) {
            let a = log(Double(REF_HZ[i - 1])), b = log(Double(REF_HZ[i]))
            let t = (log(hz) - a) / (b - a)
            return curve[i - 1] + t * (curve[i] - curve[i - 1])
        }
        return curve[n - 1]
    }

    /// A preset as dB per device band (centre frequencies in Hz), rounded to 0.5 dB.
    public static func presetBands(_ preset: String, _ centersHz: [Int]) -> [Double] {
        let curve = PRESETS[preset] ?? PRESETS["flat"]!
        return centersHz.map { Double(javaRound(curveAt(curve, Double($0)) * 2)) / 2.0 }
    }

    /// The band levels (dB) the settings ask for: the preset's, or the custom ones (missing bands flat).
    public static func wantedBands(_ s: [String: Any], _ centersHz: [Int]) -> [Double] {
        let preset = Library.optString(s, "preset", "")
        if preset != "custom" { return presetBands(preset, centersHz) }
        let b = s["bands"] as? [Any]
        return (0..<centersHz.count).map { i in b == nil ? 0 : optDouble(b!, i, 0) }
    }

    /// dB to the millibel level an Equalizer band takes, within the device's range.
    public static func toMillibel(_ db: Double, _ min: Int16, _ max: Int16) -> Int16 {
        Int16(clamp(Double(javaRound(db * 100)), Double(min), Double(max)))
    }

    // ------------------------------------------------------------ what the page needs to draw the equalizer

    /// Engine.info() in Java: {available, bands: [Hz], min, max (dB), bass, presets: [names in order],
    /// curves: {name: [dB per band]}}. On iOS: `info(centers: AudioFx.iosCenters, minDb: -12, maxDb: 12, …)`.
    public static func info(centers: [Int], minDb: Double, maxDb: Double, available: Bool, bass: Bool) -> [String: Any] {
        var curves: [String: Any] = [:]
        for k in PRESET_NAMES { curves[k] = presetBands(k, centers) }
        return ["available": available, "bands": centers, "min": minDb, "max": maxDb, "bass": bass,
                "presets": PRESET_NAMES, "curves": curves]
    }

    // ------------------------------------------------------------ org.json semantics

    /// JSONArray.optDouble(i, fallback): numbers, numeric strings, else the fallback.
    private static func optDouble(_ a: [Any], _ i: Int, _ fallback: Double) -> Double {
        i < a.count ? Library.optDouble(["v": a[i]], "v", fallback) : fallback
    }

    /// Math.round(double): halves go up (-2.5 → -2).
    static func javaRound(_ d: Double) -> Int {
        if d.isNaN { return 0 }
        let r = d.rounded(.down)
        if r >= 9.223372036854775807e18 { return Int.max }
        if r <= -9.223372036854775808e18 { return Int.min }
        return Int(r) + (d - r >= 0.5 ? 1 : 0)
    }
}
