// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MiQatKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MiQatEngine", targets: ["MiQatEngine"]),
        .library(name: "MiQatCore", targets: ["MiQatCore"]),
        .library(name: "MiQatCrypto", targets: ["MiQatCrypto"]),
    ],
    targets: [
        .target(name: "MiQatCore"),
        .target(
            name: "MiQatCrypto",
            dependencies: ["MiQatCore"],
            resources: [.copy("Resources/bip39-english.txt")]
        ),
        .target(name: "MiQatNet", dependencies: ["MiQatCore", "MiQatCrypto"]),
        .target(name: "MiQatStore", dependencies: ["MiQatCore"]),
        .target(name: "MiQatEngine", dependencies: ["MiQatCore", "MiQatCrypto", "MiQatNet", "MiQatStore"]),
        .testTarget(name: "MiQatCoreTests", dependencies: ["MiQatCore"]),
        .testTarget(name: "MiQatCryptoTests", dependencies: ["MiQatCrypto"]),
        .testTarget(name: "MiQatEngineTests", dependencies: ["MiQatEngine", "MiQatCrypto", "MiQatStore", "MiQatCore"]),
    ]
)
