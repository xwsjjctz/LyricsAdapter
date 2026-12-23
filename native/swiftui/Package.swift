// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LyricsAdapter",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "LyricsAdapter", resources: [.copy("Covers")]),
        .testTarget(name: "LyricsAdapterTests", dependencies: ["LyricsAdapter"])
    ],
    swiftLanguageModes: [.v5]
)
