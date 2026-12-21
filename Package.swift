// swift-tools-version:5.9
import PackageDescription

// sNav for iOS and macOS, release 0.2.25. Written by sNav's release workflow (docs/DESIGN.md N22); do not edit
// by hand. SNav: the navigation controller, the routers, the map binding over the sMap SDK, the voice (over sTTS,
// the STTS package of stts-releases) and the guidance view, over SNavCore (the Rust core, snav_core.xcframework).
// Documentation:
// https://open.superroute.ca/developer/snav
let release = "https://github.com/Goodneo-Solutions/snav-releases/releases/download/0.2.25"

let package = Package(
    name: "SNav",
    defaultLocalization: "en",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "SNav", targets: ["SNav"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Goodneo-Solutions/smap-sdk-releases", exact: "1.6.58"),
        // sTTS (Superroute's text-to-speech, split out of sNav): the voice's engine, speaker and voice choice.
        .package(url: "https://github.com/Goodneo-Solutions/stts-releases", exact: "0.1.1"),
    ],
    targets: [
        .binaryTarget(
            name: "SNavCore",
            url: "\(release)/snav_core.xcframework.zip",
            checksum: "511cd448297abaf1b5db7d1b35e95e465d8e10ebfb06fce0943e6a68421fcf1b"
        ),
        .target(
            name: "SNav",
            dependencies: [
                "SNavCore",
                .product(name: "SMap", package: "smap-sdk-releases", condition: .when(platforms: [.iOS])),
                .product(name: "SMapMac", package: "smap-sdk-releases", condition: .when(platforms: [.macOS])),
                .product(name: "STTS", package: "stts-releases"),
            ],
            path: "Sources/SNav",
            resources: [.process("Resources")]
        ),
    ]
)
