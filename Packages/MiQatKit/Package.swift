// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MiQatKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MiQatEngine", targets: ["MiQatEngine"]),
        .library(name: "MiQatCore", targets: ["MiQatCore"]),
        .library(name: "MiQatCrypto", targets: ["MiQatCrypto"]),
        .library(name: "MiQatNet", targets: ["MiQatNet"]),
        .library(name: "MiQatStore", targets: ["MiQatStore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "MiQatCore"),
        .target(
            name: "MiQatCrypto",
            dependencies: ["MiQatCore"],
            resources: [.copy("Resources/bip39-english.txt")]
        ),
        .target(name: "MiQatNet", dependencies: ["MiQatCore", "MiQatCrypto"]),
        .target(name: "MiQatStore", dependencies: ["MiQatCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "MiQatEngine", dependencies: ["MiQatCore", "MiQatCrypto", "MiQatNet", "MiQatStore"]),
        .testTarget(name: "MiQatCoreTests", dependencies: ["MiQatCore"]),
        .testTarget(
            name: "MiQatStoreTests",
            dependencies: ["MiQatStore", "MiQatCore", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "MiQatCryptoTests",
            dependencies: ["MiQatCrypto"],
            resources: [.copy("Resources/noise-ik-vector.json")]
        ),
        .testTarget(name: "MiQatNetTests", dependencies: ["MiQatNet", "MiQatCore"]),
        .testTarget(name: "MiQatEngineTests", dependencies: ["MiQatEngine", "MiQatCrypto", "MiQatStore", "MiQatCore"]),
    ]
)
