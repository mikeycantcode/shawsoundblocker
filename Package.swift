// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShawSoundBlocker",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "ShawSoundBlocker", path: "Sources/ShawSoundBlocker")
    ]
)
