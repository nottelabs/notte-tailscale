// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotteExitKit",
    platforms: [.iOS("18.1"), .macOS(.v15)],
    products: [
        .library(name: "NotteExitKit", targets: ["NotteExitKit"]),
    ],
    targets: [
        // Built by ios/scripts/build-tailscalekit.sh (libtailscale plus the
        // exit node shim). Device and simulator slices only.
        .binaryTarget(name: "TailscaleKit", path: "../build/TailscaleKit.xcframework"),

        // Status types and parsing, without TailscaleKit, so they can be
        // tested on a Mac with `swift test`.
        .target(name: "NotteExitKitCore"),

        .target(
            name: "NotteExitKit",
            dependencies: [
                "NotteExitKitCore",
                .target(name: "TailscaleKit", condition: .when(platforms: [.iOS])),
            ]
        ),

        .testTarget(
            name: "NotteExitKitCoreTests",
            dependencies: ["NotteExitKitCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
