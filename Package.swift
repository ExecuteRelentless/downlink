// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Downlink",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Downlink", targets: ["DownlinkApp"]),
    ],
    targets: [
        .target(name: "DownlinkKit"),
        .executableTarget(name: "DownlinkApp", dependencies: ["DownlinkKit"]),
        // Build-time only: notices, prune and manifest for the bundled engine.
        .target(name: "BundleKit", dependencies: ["DownlinkKit"]),
        .executableTarget(name: "bundletool", dependencies: ["BundleKit", "DownlinkKit"]),
        .testTarget(
            name: "DownlinkKitTests",
            dependencies: ["DownlinkKit", "BundleKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
