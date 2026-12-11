// Port of CoverColor.java.
// The main colour of a cover, for the now-playing background: the hue that the most colourful pixels share
// (pixels weighted by saturation, near-black and near-white ones left out). Works on ARGB pixels (as `UInt32`, the
// way Android's Bitmap.getPixels hands them over); reading an image into pixels is the app's job. Foundation only.
import Foundation

public enum CoverColor {

    private static let bins = 36

    /// [hue 0..360, saturation 0..1] of the main colour; saturation 0 for a black-and-white cover; nil if empty.
    public static func main(_ argb: [UInt32]?) -> [Float]? {
        guard let argb = argb, !argb.isEmpty else { return nil }
        var weight = [Double](repeating: 0, count: bins), x = weight, y = weight, sat = weight
        var colourful = 0.0, all = 0.0
        for p in argb {
            if (p >> 24) < 128 { continue }                                     // transparent
            let hsv = CoverColor.hsv(p)
            all += 1
            if hsv[2] < 0.15 || (hsv[2] > 0.95 && hsv[1] < 0.1) { continue }   // black, white
            let w = Double(hsv[1] * hsv[1]) * (0.3 + Double(hsv[2]))         // colourful pixels count most
            if hsv[1] < 0.15 { continue }
            colourful += 1
            let b = min(bins - 1, Int(hsv[0] / 360 * Float(bins)))
            weight[b] += w
            let rad = Double(hsv[0]) * degreesToRadians
            x[b] += cos(rad) * w
            y[b] += sin(rad) * w
            sat[b] += Double(hsv[1]) * w
        }
        if all == 0 { return nil }
        if colourful / all < 0.05 { return [0, 0] }
        // the strongest bin together with its neighbours (a hue on a bin border is not split in two)
        var best = 0
        var bestW = -1.0
        for b in 0..<bins {
            let w = weight[(b + bins - 1) % bins] + weight[b] + weight[(b + 1) % bins]
            if w > bestW {
                bestW = w
                best = b
            }
        }
        var sx = 0.0, sy = 0.0, ss = 0.0, sw = 0.0
        for d in -1...1 {
            let b = (best + d + bins) % bins
            sx += x[b]
            sy += y[b]
            ss += sat[b]
            sw += weight[b]
        }
        let hue = Float((atan2(sy, sx) * radiansToDegrees + 360).truncatingRemainder(dividingBy: 360))
        return [hue, Float(ss / sw)]
    }

    /// [hue 0..360, saturation 0..1, value 0..1] of a pixel.
    public static func hsv(_ argb: UInt32) -> [Float] {
        let r = Float((argb >> 16) & 0xff) / 255, g = Float((argb >> 8) & 0xff) / 255, b = Float(argb & 0xff) / 255
        let mx = max(r, max(g, b)), mn = min(r, min(g, b)), d = mx - mn
        var h: Float
        if d == 0 { h = 0 }
        else if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = 60 * ((b - r) / d + 2) }
        else { h = 60 * ((r - g) / d + 4) }
        if h < 0 { h += 360 }
        return [h, mx == 0 ? 0 : d / mx, mx]
    }

    // the constants java.lang.Math uses for toRadians / toDegrees
    private static let degreesToRadians = 0.017453292519943295
    private static let radiansToDegrees = 57.29577951308232
}
