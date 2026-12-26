// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VibeEnvStudio",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "VibeEnvStudio", targets: ["VibeEnvStudio"])
    ],
    targets: [
        .executableTarget(
            name: "VibeEnvStudio",
            path: "Sources/VibeEnvStudio",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
