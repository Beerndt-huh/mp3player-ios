// swift-tools-version:5.9
// The app's logic that needs no iOS frameworks: tags, library, matching, playlists. Foundation only, so it builds and
// its tests run on Linux too (`swift test` in this folder). Ported from the Android app's Java classes; each file
// names its Java original. One dependency: ZIPFoundation, for the backup files (Backup.swift); it builds on Linux too.
import PackageDescription

let package = Package(
    name: "MP3Core",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MP3Core", targets: ["MP3Core"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", .upToNextMinor(from: "0.9.20")),
    ],
    targets: [
        .target(name: "MP3Core", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "MP3CoreTests", dependencies: ["MP3Core", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
    ]
)
