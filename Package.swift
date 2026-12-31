// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NeatFlix",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "NeatFlix", path: "Sources/NeatFlix")
    ]
)
