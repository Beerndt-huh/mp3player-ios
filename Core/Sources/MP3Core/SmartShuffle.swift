// Port of SmartShuffle.java.
// A shuffle order that feels more random than a plain one: songs heard less often tend to come earlier, and the same
// artist does not play twice in a row when that can be avoided. The song playing now stays first. Foundation only.
import Foundation

public enum SmartShuffle {

    /// The play order (indexes into the queue) starting with current. artists = each song's main artist (lower case,
    /// "" = unknown), plays = how often each was played. `rnd` stands in for java.util.Random.
    public static func order<R: RandomNumberGenerator>(_ artists: [String], _ plays: [Int], _ current: Int,
                                                       _ rnd: inout R) -> [Int] {
        let n = artists.count
        var keyed: [(key: Double, index: Int)] = []
        for i in 0..<n {
            if i == current { continue }
            // weighted random order (Efraimidis–Spirakis): weight 1 for unheard songs, less for often heard ones
            let w = 1 / (1 + Double(max(0, plays[i]))).squareRoot()
            keyed.append((pow(Double.random(in: 0..<1, using: &rnd), 1 / w), i))
        }
        // stable, like Collections.sort: equal keys keep their order
        keyed = keyed.enumerated().sorted { a, b in
            a.element.key != b.element.key ? a.element.key > b.element.key : a.offset < b.offset
        }.map { $0.element }
        var l: [Int] = []
        if current >= 0 && current < n { l.append(current) }
        for k in keyed { l.append(k.index) }
        spreadArtists(&l, artists)
        return l
    }

    /// Moves songs so neighbours have different artists where possible (the first song stays).
    public static func spreadArtists(_ l: inout [Int], _ artists: [String]) {
        var i = 1
        while i < l.count {
            let prev = artists[l[i - 1]], here = artists[l[i]]
            if prev.isEmpty || prev != here {
                i += 1
                continue
            }
            var fixed = false
            // a later song by someone else comes forward
            var j = i + 1
            while j < l.count && !fixed {
                let a = artists[l[j]]
                if a != prev && (j == i + 1 || a != artists[l[i + 1]]) {
                    l.insert(l.remove(at: j), at: i)
                    fixed = true
                }
                j += 1
            }
            // none left (the rest is all by this artist): move this song back between two other artists
            var k = 1
            while k < i && !fixed {
                if here != artists[l[k - 1]] && here != artists[l[k]] {
                    l.insert(l.remove(at: i), at: k)
                    fixed = true
                    i -= 1                                      // the song now at i needs a look too
                }
                k += 1
            }
            i += 1
        }
    }
}
