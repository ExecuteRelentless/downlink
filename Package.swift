// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Torlink",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Torlink", targets: ["TorlinkApp"]),
    ],
    targets: [
        .target(name: "TorlinkKit"),
        .executableTarget(name: "TorlinkApp", dependencies: ["TorlinkKit"]),
        // Build-time only: notices, prune and manifest for the bundled engine.
        .target(name: "BundleKit", dependencies: ["TorlinkKit"]),
        .executableTarget(name: "bundletool", dependencies: ["BundleKit"]),
        .testTarget(
            name: "TorlinkKitTests",
            dependencies: ["TorlinkKit", "BundleKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
