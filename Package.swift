// swift-tools-version:5.9
import PackageDescription

// sNav for iOS and macOS, release 0.5.8. Written by sNav's release workflow (docs/DESIGN.md N22); do not edit
// by hand. SNav: the navigation controller, the routers, the map binding over the sMap SDK, the voice (over sTTS,
// the STTS package of stts-releases) and the guidance view, over SNavCore (the Rust core, snav_core.xcframework).
// Documentation:
// https://open.superroute.ca/developer/snav
let release = "https://github.com/Goodneo-Solutions/snav-releases/releases/download/0.5.8"

let package = Package(
    name: "SNav",
    defaultLocalization: "en",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "SNav", targets: ["SNav"]),
        // The lock screen's Live Activity (0.2.26, DESIGN N93): its attributes and the ready widget, alone, for the app's
        // Widget Extension (which imports only this; SNav re-exports it).
        .library(name: "SNavLiveActivity", targets: ["SNavLiveActivity"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Goodneo-Solutions/smap-sdk-releases", .upToNextMinor(from: "1.8.2")),
        // sTTS (Superroute's text-to-speech, split out of sNav): the voice's engine, speaker and voice choice.
        .package(url: "https://github.com/Goodneo-Solutions/stts-releases", exact: "0.1.7"),
    ],
    targets: [
        .binaryTarget(
            name: "SNavCore",
            url: "\(release)/snav_core.xcframework.zip",
            checksum: "cbde08782d81f66e5e9103b2edf74c1beb83ac1ceaf1f5e0ea12f2596c08ecc7"
        ),
        .target(name: "SNavLiveActivity", path: "Sources/SNavLiveActivity"),
        .target(
            name: "SNav",
            dependencies: [
                "SNavCore",
                "SNavLiveActivity",
                .product(name: "SMap", package: "smap-sdk-releases", condition: .when(platforms: [.iOS])),
                .product(name: "SMapMac", package: "smap-sdk-releases", condition: .when(platforms: [.macOS])),
                .product(name: "STTS", package: "stts-releases"),
            ],
            path: "Sources/SNav",
            resources: [.process("Resources")]
        ),
    ]
)
