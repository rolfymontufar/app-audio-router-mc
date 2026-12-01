// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppAudioRouterMC",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "AppAudioRouterMC", path: "Sources/AppAudioRouterMC")
    ]
)
