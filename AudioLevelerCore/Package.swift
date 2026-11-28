// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "AudioLevelerCore",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "AudioLevelerCore", targets: ["AudioLevelerCore"])
    ],
    targets: [
        .target(
            name: "AudioLevelerCore",
            resources: [.copy("Resources/bd.rnnn")]),
        .testTarget(name: "AudioLevelerCoreTests", dependencies: ["AudioLevelerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
