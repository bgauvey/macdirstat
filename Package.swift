// swift-tools-version:5.9
import PackageDescription

// Note: scripts/build.sh builds the .app with swiftc directly and does not need this manifest
// (useful when a Command Line Tools install has a broken PackageDescription library).
let package = Package(
    name: "MacDirStat",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MacDirStat", path: "Sources/MacDirStat")
    ]
)
