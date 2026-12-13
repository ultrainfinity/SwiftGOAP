// swift-tools-version:6.0
import PackageDescription

// The benchmark suite is a package of its own, next to the library rather
// than inside it. The library's manifest stays free of executables and of
// Foundation; the suite may use both. Run it with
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
    ],
    // Kept in the Swift 5 language mode: in Swift 6 mode the top-level code
    // of main.swift stops compiling on concurrency checks (stderr, options).
    swiftLanguageModes: [.v5]
)
