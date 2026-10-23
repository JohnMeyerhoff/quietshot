// swift-tools-version: 5.10
import PackageDescription

// QuietShotMenu — the menu-bar face of `quietshot-lease`.
//
// No dependencies and no Xcode project on purpose: it reads and writes a
// handful of files in the lease directory, and `swift run` is the whole
// install story.
let package = Package(
    name: "QuietShotMenu",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "QuietShotMenu", path: "Sources/QuietShotMenu"),
        .testTarget(name: "QuietShotMenuTests", dependencies: ["QuietShotMenu"])
    ]
)
