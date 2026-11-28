// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sidekick",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sidekick", targets: ["Sidekick"]),
        .executable(name: "sidekick-cli", targets: ["sidekick-cli"]),
        .library(name: "SidekickCore", targets: ["SidekickCore"]),
    ],
    targets: [
        // Agent loop, Ollama client, tools and safety policy. No UI.
        .target(name: "SidekickCore"),
        // The menu-bar app with the floating panel.
        .executableTarget(name: "Sidekick", dependencies: ["SidekickCore"]),
        // Headless runner used for testing the agent against the local model.
        .executableTarget(name: "sidekick-cli", dependencies: ["SidekickCore"]),
        .testTarget(name: "SidekickCoreTests", dependencies: ["SidekickCore"]),
    ],
    swiftLanguageModes: [.v5]
)
