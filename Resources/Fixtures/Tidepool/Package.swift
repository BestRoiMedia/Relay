// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tidepool",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Tidepool", path: "Sources"),
        .testTarget(name: "TidepoolTests", dependencies: ["Tidepool"], path: "Tests")
    ]
)
