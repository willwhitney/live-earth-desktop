// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveEarth",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "live-earth", targets: ["LiveEarth"])],
    targets: [
        .target(name: "SpaceBridge"),
        .executableTarget(name: "LiveEarth", dependencies: ["SpaceBridge"]),
        .testTarget(name: "LiveEarthTests", dependencies: ["LiveEarth"]),
    ]
)
