// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BlurtCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "BlurtCore", targets: ["BlurtCore"]),
        .library(name: "BlurtSpeech", targets: ["BlurtSpeech"]),
        .executable(name: "BlurtQwenProbe", targets: ["BlurtQwenProbe"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/Blaizzy/mlx-audio-swift.git",
            revision: "d302a5c6080d2bb97bae38c7418f82abb76013b6"
        ),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.31.4")
    ],
    targets: [
        .target(name: "BlurtCore"),
        .target(
            name: "BlurtQwen",
            dependencies: [
                "BlurtCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioVAD", package: "mlx-audio-swift")
            ],
            resources: [.copy("Resources/SileroVAD")]
        ),
        .target(name: "BlurtSpeech", dependencies: ["BlurtCore", "BlurtQwen"]),
        .executableTarget(name: "BlurtQwenProbe", dependencies: ["BlurtCore", "BlurtQwen"]),
        .testTarget(name: "BlurtCoreTests", dependencies: ["BlurtCore"]),
        .testTarget(name: "BlurtSpeechTests", dependencies: ["BlurtCore", "BlurtSpeech"]),
        .testTarget(name: "BlurtQwenTests", dependencies: ["BlurtCore", "BlurtQwen"])
    ]
)
