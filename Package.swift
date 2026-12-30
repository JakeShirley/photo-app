// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PhotoApp",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PanoramaKit", path: "Sources/PanoramaKit"),
        .executableTarget(name: "PhotoApp", dependencies: ["PanoramaKit"], path: "Sources/PhotoApp"),
        .testTarget(name: "PanoramaKitTests", dependencies: ["PanoramaKit"], path: "Tests/PanoramaKitTests"),
        .testTarget(name: "PhotoAppTests", dependencies: ["PhotoApp"]),
    ]
)
