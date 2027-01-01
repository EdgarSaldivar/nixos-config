// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AmonDin",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "AmonDin"),
        .testTarget(name: "AmonDinTests", dependencies: ["AmonDin"]),
    ]
)
