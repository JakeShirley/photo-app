// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PhotoApp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "PhotoApp", path: "Sources/PhotoApp")
    ]
)
