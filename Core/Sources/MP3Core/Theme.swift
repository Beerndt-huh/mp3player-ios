// Port of Theme.java.
// Colour helpers for the light / dark theme and the wallpaper accent. Foundation only: tested on Linux too.
// Colours are ARGB in an `Int` (0xff1ed760); `parse` returns -1 for "not a colour", like the Java int.
import Foundation

public enum Theme {

    public static func hex(_ argb: Int) -> String {
        let rgb = argb & 0xffffff
        let digits = String(rgb, radix: 16)
        return "#" + String(repeating: "0", count: max(0, 6 - digits.count)) + digits
    }

    /// -1 when not a #rrggbb colour.
    public static func parse(_ hex: String?) -> Int {
        guard let hex = hex else { return -1 }
        let u = Array(hex.unicodeScalars)
        guard u.count == 7, u[0] == "#", u.dropFirst().allSatisfy(isHexDigit),
              let rgb = Int(String(hex.dropFirst()), radix: 16) else { return -1 }
        return 0xff000000 | rgb
    }

    private static func isHexDigit(_ c: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(c) || ("a"..."f").contains(c) || ("A"..."F").contains(c)
    }

    /// Relative luminance (WCAG), 0 = black .. 1 = white.
    public static func luminance(_ argb: Int) -> Double {
        let r = lin((argb >> 16) & 0xff), g = lin((argb >> 8) & 0xff), b = lin(argb & 0xff)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private static func lin(_ c: Int) -> Double {
        let v = Double(c) / 255.0
        return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    /// Text colour on top of an accent: white when it reaches 3:1 contrast (buttons, chips), else black.
    public static func onColor(_ argb: Int) -> String {
        1.05 / (luminance(argb) + 0.05) >= 3.0 ? "#ffffff" : "#000000"
    }

    /// Whether the bars on this background need dark icons.
    public static func isLight(_ argb: Int) -> Bool {
        luminance(argb) > 0.5
    }
}
