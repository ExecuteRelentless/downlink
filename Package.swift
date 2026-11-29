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
        .testTarget(
            name: "TorlinkKitTests",
            dependencies: ["TorlinkKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
