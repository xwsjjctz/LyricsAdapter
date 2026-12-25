// swift-tools-version: 6.1
import Foundation
import PackageDescription

// A distributed source archive includes both packages. A checkout resolves the
// same versions from their upstream repositories using Package.resolved.
let bundled = FileManager.default.fileExists(atPath: "Vendor/GRDB.swift/Package.swift")
let libraries: [Target.Dependency] = [
    "StatusLyricsAppKit",
    .product(name: "GRDB", package: "GRDB.swift"),
    .product(name: "MelismaKit", package: "melismakit"),
    .product(name: "MelismaBackground", package: "melismakit")
] + (bundled ? [] : [.product(name: "Sparkle", package: "Sparkle")])

// With Swift Build, the linker can record the deployment target as the SDK
// version too. AppKit then renders pre-26 controls even on a current Mac.
// Keep the deployment target independent of the SDK used for this build.
let minimumMacOS = "15.0"
let appLink: [LinkerSetting] = {
    guard let root = ProcessInfo.processInfo.environment["SDKROOT"],
          let data = try? Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("SDKSettings.json")),
          let sdk = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let version = sdk["Version"] as? String, Int(version.prefix(while: \.isNumber)) ?? 0 >= 26,
          version.allSatisfy({ $0.isNumber || $0 == "." }) else { return [] }
    return [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos",
                          "-Xlinker", minimumMacOS, "-Xlinker", version], .when(platforms: [.macOS]))]
}()

let package = Package(
    name: "LyricsAdapter",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(minimumMacOS)],
    dependencies: bundled ? [
        .package(path: "Vendor/GRDB.swift"),
        .package(path: "Vendor/melismakit")
    ] : [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
        .package(url: "https://github.com/kmgcc/melismakit.git", exact: "1.2.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.9.6")
    ],
    targets: [
        .target(name: "StatusLyricsAppKit", linkerSettings: [.linkedFramework("AppKit")]),
        .executableTarget(name: "LyricsAdapter", dependencies: libraries,
                          resources: [.copy("Covers"), .process("Resources")],
                          linkerSettings: appLink),
        .testTarget(name: "LyricsAdapterTests", dependencies: ["LyricsAdapter"] + libraries)
    ],
    swiftLanguageModes: [.v5]
)
