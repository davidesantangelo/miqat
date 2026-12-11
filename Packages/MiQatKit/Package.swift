// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MiQatKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MiQatEngine", targets: ["MiQatEngine"]),
        .library(name: "MiQatCore", targets: ["MiQatCore"]),
    ],
    targets: [
        .target(name: "MiQatCore"),
        .target(name: "MiQatCrypto", dependencies: ["MiQatCore"]),
        .target(name: "MiQatNet", dependencies: ["MiQatCore", "MiQatCrypto"]),
        .target(name: "MiQatStore", dependencies: ["MiQatCore"]),
        .target(name: "MiQatEngine", dependencies: ["MiQatCore", "MiQatCrypto", "MiQatNet", "MiQatStore"]),
        .testTarget(name: "MiQatCoreTests", dependencies: ["MiQatCore"]),
        .testTarget(name: "MiQatCryptoTests", dependencies: ["MiQatCrypto"]),
    ]
)
