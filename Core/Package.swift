// swift-tools-version:5.9
// The app's logic that needs no iOS frameworks: tags, library, matching, playlists. Foundation only, so it builds and
// its tests run on Linux too (`swift test` in this folder). Ported from the Android app's Java classes; each file
// names its Java original.
import PackageDescription

let package = Package(
    name: "MP3Core",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MP3Core", targets: ["MP3Core"])],
    targets: [
        .target(name: "MP3Core"),
        .testTarget(name: "MP3CoreTests", dependencies: ["MP3Core"]),
    ]
)
