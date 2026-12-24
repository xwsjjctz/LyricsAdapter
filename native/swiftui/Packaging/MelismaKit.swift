// swift-tools-version: 6.1
// macOS playback targets only, adapted from MelismaKit 1.2.0 (AGPL-3.0-only).
// No demo, bench, optional formats, upstream tests or lyric fixtures.
import PackageDescription

let package = Package(
    name: "MelismaKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MelismaKit", targets: ["MelismaKit"]),
        .library(name: "MelismaBackground", targets: ["MelismaBackground"])
    ],
    targets: [
        .target(name: "MelismaModel"),
        .target(name: "MelismaTTML", dependencies: ["MelismaModel"]),
        .target(name: "MelismaKit", dependencies: ["MelismaModel", "MelismaTTML"], resources: [.copy("Shaders")]),
        .target(name: "MelismaBackground", resources: [.copy("Shaders")])
    ],
    swiftLanguageModes: [.v5]
)
