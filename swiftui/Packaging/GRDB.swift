// swift-tools-version: 6.1
// macOS library targets only, adapted from GRDB.swift 7.12.1 (MIT).
import PackageDescription

let package = Package(
    name: "GRDB",
    defaultLocalization: "en",
    platforms: [.macOS(.v10_15)],
    products: [.library(name: "GRDB", targets: ["GRDB"])],
    targets: [
        .systemLibrary(name: "GRDBSQLite"),
        .target(name: "GRDB", dependencies: ["GRDBSQLite"], path: "GRDB",
                resources: [.copy("PrivacyInfo.xcprivacy")],
                swiftSettings: [.define("SQLITE_ENABLE_FTS5"), .define("SQLITE_ENABLE_SNAPSHOT"),
                                .enableUpcomingFeature("MemberImportVisibility")])
    ]
)
