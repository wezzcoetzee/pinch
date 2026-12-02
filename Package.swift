// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pinch",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PinchKit"),
        .executableTarget(name: "Pinch", dependencies: ["PinchKit"]),
        .testTarget(name: "PinchKitTests", dependencies: ["PinchKit"]),
    ],
    swiftLanguageModes: [.v6]
)
