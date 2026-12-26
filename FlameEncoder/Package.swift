// swift-tools-version: 6.1
import PackageDescription

// FLAME (github.com/marcoarment/flame): Forecast's podcast-tuned fork of the
// LAME MP3 encoder, LGPL. CFlame is its libmp3lame, unmodified apart from
// config.h; FlameEncoder is the small Swift layer the app calls. See README.md
// for the upstream commit and how to update.
let package = Package(
    name: "FlameEncoder",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "FlameEncoder", targets: ["FlameEncoder"])
    ],
    targets: [
        .target(
            name: "CFlame",
            exclude: ["COPYING"],
            publicHeadersPath: "include",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .headerSearchPath("."),
                .headerSearchPath("libmp3lame"),
                // Upstream's own flags. They are set here, not left to the
                // build configuration, because a Debug build would otherwise
                // compile the encoder unoptimized and conversions would crawl.
                .unsafeFlags(["-w", "-O3", "-ffast-math"]),
            ]
        ),
        .target(name: "FlameEncoder", dependencies: ["CFlame"]),
        .testTarget(name: "FlameEncoderTests", dependencies: ["FlameEncoder"]),
    ],
    swiftLanguageModes: [.v5]
)
