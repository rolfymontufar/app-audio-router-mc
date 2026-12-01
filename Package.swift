// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BrowserAudioRouter",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "BrowserAudioRouter", path: "Sources/BrowserAudioRouter")
    ]
)
