// swift-tools-version:5.9
import PackageDescription

// sNav for iOS and macOS, release 0.2.10. Written by sNav's release workflow (docs/DESIGN.md N22); do not edit
// by hand. SNav: the navigation controller, the routers, the map binding over the sMap SDK, the voice and the
// guidance view, over SNavCore (the Rust core, snav_core.xcframework). Documentation:
// https://open.superroute.ca/developer/snav
let release = "https://github.com/Goodneo-Solutions/snav-releases/releases/download/0.2.10"

let package = Package(
    name: "SNav",
    defaultLocalization: "en",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "SNav", targets: ["SNav"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Goodneo-Solutions/smap-sdk-releases", exact: "1.6.20"),
    ],
    targets: [
        .binaryTarget(
            name: "SNavCore",
            url: "\(release)/snav_core.xcframework.zip",
            checksum: "e339d006444acfc165759f1424462932b3b364c8f8f91eb1711afde8fd576ad4"
        ),
        .target(
            name: "SNav",
            dependencies: [
                "SNavCore",
                .product(name: "SMap", package: "smap-sdk-releases", condition: .when(platforms: [.iOS])),
                .product(name: "SMapMac", package: "smap-sdk-releases", condition: .when(platforms: [.macOS])),
            ],
            path: "Sources/SNav",
            resources: [.process("Resources")]
        ),
    ]
)
