// swift-tools-version: 6.1
import Foundation
import PackageDescription

// A distributed source archive includes both packages. A checkout resolves the
// same versions from their upstream repositories using Package.resolved.
let bundled = FileManager.default.fileExists(atPath: "Vendor/GRDB.swift/Package.swift")
let libraries: [Target.Dependency] = [
    .product(name: "GRDB", package: "GRDB.swift"),
    .product(name: "MelismaKit", package: "melismakit"),
    .product(name: "MelismaBackground", package: "melismakit")
]

let package = Package(
    name: "LyricsAdapter",
    platforms: [.macOS(.v15)],
    dependencies: bundled ? [
        .package(path: "Vendor/GRDB.swift"),
        .package(path: "Vendor/melismakit")
    ] : [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
        .package(url: "https://github.com/kmgcc/melismakit.git", exact: "1.2.0")
    ],
    targets: [
        .executableTarget(name: "LyricsAdapter", dependencies: libraries, resources: [.copy("Covers")]),
        .testTarget(name: "LyricsAdapterTests", dependencies: ["LyricsAdapter"] + libraries)
    ],
    swiftLanguageModes: [.v5]
)
