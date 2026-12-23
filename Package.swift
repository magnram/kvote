// swift-tools-version:5.9
// For `swift build` and `swift test`. The app itself is built by build.sh.
import PackageDescription

let package = Package(
    name: "Kvote",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Kvote"),
        .testTarget(name: "KvoteTests", dependencies: ["Kvote"]),
    ]
)
