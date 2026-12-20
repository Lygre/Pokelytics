// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pokelytics",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PokelyticsCore", targets: ["PokelyticsCore"]),
        .executable(name: "RecommendationBenchmark", targets: ["RecommendationBenchmark"]),
        .executable(name: "PokelyticsCodecCheck", targets: ["PokelyticsCodecCheck"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "PokelyticsCore", dependencies: ["CSQLite"], resources: [.process("Resources")]),
        .target(name: "EditBenchmarkSupport", dependencies: ["PokelyticsCore"]),
        .executableTarget(name: "RecommendationBenchmark", dependencies: ["PokelyticsCore", "EditBenchmarkSupport"]),
        .testTarget(name: "EditBenchmarkSupportTests", dependencies: ["PokelyticsCore", "EditBenchmarkSupport"]),
        .executableTarget(name: "PokelyticsCodecCheck", dependencies: ["PokelyticsCore"]),
        .testTarget(name: "PokelyticsCoreTests", dependencies: ["PokelyticsCore"], resources: [.copy("Fixtures")])
    ]
)
