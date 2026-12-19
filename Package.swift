// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveEarth",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "live-earth", targets: ["LiveEarth"])],
    targets: [
        .executableTarget(name: "LiveEarth"),
        .testTarget(name: "LiveEarthTests", dependencies: ["LiveEarth"]),
    ]
)
