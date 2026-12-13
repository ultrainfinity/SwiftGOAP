// swift-tools-version:5.9
import PackageDescription

// The benchmark suite is a package of its own, next to the library rather
// than inside it. The library's manifest stays free of executables, of
// Foundation and of anything newer than Swift 5.7; the suite may use all
// three. Run it with
//
//     swift run -c release --package-path Benchmarks
let package = Package(
    name: "SwiftGOAPBenchmarks",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(name: "SwiftGOAP", path: "..")
    ],
    targets: [
        .executableTarget(
            name: "SwiftGOAPBenchmarks",
            dependencies: [.product(name: "SwiftGOAP", package: "SwiftGOAP")]
        )
    ]
)
