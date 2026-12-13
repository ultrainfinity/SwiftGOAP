// swift-tools-version:5.7
import PackageDescription

// Not part of the SwiftGOAP package: a client of it that never imports
// Foundation. CI builds and runs it on Linux, where such an executable links
// only the Swift standard library — so a call into libm (or anything else the
// library does not link itself) fails here. The test target cannot catch
// that: XCTest brings Foundation, and with it libm, into the test binary.
let package = Package(
    name: "NoFoundationLinkCheck",
    platforms: [
        .macOS(.v10_15)
    ],
    dependencies: [
        .package(name: "SwiftGOAP", path: "../..")
    ],
    targets: [
        .executableTarget(
            name: "NoFoundationLinkCheck",
            dependencies: ["SwiftGOAP"],
            path: "Sources/NoFoundationLinkCheck"
        )
    ]
)
