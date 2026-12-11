// Port of FolderExport.java.
// Copies playlists or albums into a folder the user picked: one subfolder per group, songs numbered in list order
// ("01 - Artist - Title.mp3") so any player or file manager shows them in the right order. Existing folders are
// never overwritten: the new one is renamed ("Name (1)"), as Android's document provider does. The app picks the
// folder and keeps access to it while `run` copies.
import Foundation

public enum FolderExport {

    public typealias Listener = (_ done: Int, _ total: Int, _ name: String) -> Void

    /// A named list of songs (file names) that becomes one folder.
    public struct Group: Sendable {
        public let name: String
        public let files: [String]

        public init(_ name: String, _ files: [String]) {
            self.name = name
            self.files = files
        }
    }

    public struct Result {
        public var folders = 0, files = 0, failed = 0, missing = 0
    }

    /// A folder name for a group (playlist or album): no characters storage rejects, no leading / trailing dots.
    public static func folderName(_ name: String?) -> String {
        let n = Library.safeFileName(name ?? "")
        // ^[.\s]+|[.\s]+$ (Java's \s: ASCII white space)
        let strip: (Unicode.Scalar) -> Bool = { $0 == "." || " \t\n\u{0B}\u{0C}\r".unicodeScalars.contains($0) }
        var s = Array(n.unicodeScalars)
        while let f = s.first, strip(f) { s.removeFirst() }
        while let l = s.last, strip(l) { s.removeLast() }
        let out = String(String.UnicodeScalarView(s))
        return out.isEmpty ? "Playlist" : out
    }

    /// "03 - Song.mp3": the position padded to the width of the list size (at least two digits).
    public static func fileName(_ position: Int, _ total: Int, _ trackFileName: String) -> String {
        let width = max(2, String(total).count)
        let digits = String(position)
        let padded = digits.count < width ? String(repeating: "0", count: width - digits.count) + digits : digits
        return padded + " - " + Library.safeFileName(trackFileName)
    }

    /// The folder to create for a name: the name itself, else "name (1)", "name (2)" … (never an existing one).
    static func newFolder(_ root: URL, _ name: String) -> URL {
        let fm = FileManager.default
        var f = root.appendingPathComponent(name, isDirectory: true)
        var n = 1
        while fm.fileExists(atPath: f.path) {
            f = root.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        return f
    }

    /// Exports the groups into the picked folder. Blocks: run it on a background queue.
    public static func run(_ lib: Library, _ root: URL, _ groups: [Group], _ listener: Listener?) -> Result {
        var res = Result()
        let fm = FileManager.default

        // resolve the songs first: deleted ones are counted as missing
        var lists: [[Library.Track]] = []
        var total = 0
        for g in groups {
            var tl: [Library.Track] = []
            for id in g.files {
                if let t = lib.find(id) { tl.append(t) } else { res.missing += 1 }
            }
            lists.append(tl)
            total += tl.count
        }

        var done = 0
        for (i, tl) in lists.enumerated() where !tl.isEmpty {
            let dir = newFolder(root, folderName(groups[i].name))
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            } catch {
                Logs.w("export: cannot create folder for " + groups[i].name, error)
                res.failed += tl.count
                done += tl.count
                continue
            }
            res.folders += 1
            for (j, t) in tl.enumerated() {
                done += 1
                listener?(done, total, t.displayTitle())
                if copy(dir.appendingPathComponent(fileName(j + 1, tl.count, t.id), isDirectory: false), t) {
                    res.files += 1
                } else {
                    res.failed += 1
                }
            }
        }
        Logs.i("export: \(res.folders) folders, \(res.files) files, \(res.failed) failed")
        return res
    }

    private static func copy(_ dest: URL, _ t: Library.Track) -> Bool {
        let fm = FileManager.default
        do {
            try fm.copyItem(at: t.file, to: dest)
            return true
        } catch {
            Logs.w("export failed: " + t.id, error)
            try? fm.removeItem(at: dest)         // no half-written file
            return false
        }
    }
}
