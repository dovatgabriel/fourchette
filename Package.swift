// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Fourchette",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Fourchette", targets: ["Fourchette"]),
    ],
    targets: [
        // Everything that touches git: process execution, parsing, models, graph layout. No UI.
        .target(name: "GitKit"),
        .executableTarget(name: "Fourchette", dependencies: ["GitKit"]),
        .testTarget(
            name: "GitKitTests",
            dependencies: ["GitKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
