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
        // Full-screen terminal drawing and keys for the `fourchette` command. No dependency, no git.
        .target(name: "TerminalKit"),
        .executableTarget(
            name: "Fourchette",
            dependencies: ["GitKit", "TerminalKit"],
            // Cascadia Code (SIL OFL 1.1, license alongside), the default UI and code font; provider marks (CC0).
            resources: [.copy("Resources/Fonts"), .copy("Resources/AppIcon.icns"), .copy("Resources/ProviderIcons")]
        ),
        .testTarget(
            name: "GitKitTests",
            dependencies: ["GitKit"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"]),
    ]
)
