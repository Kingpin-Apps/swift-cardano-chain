// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

/// Where the NodeSocket backend builds: a node's Unix socket is local, and
/// iOS, tvOS, watchOS and visionOS have none to reach.
let nodeSocketPlatforms: [Platform] = [.macOS, .linux]

let package = Package(
    name: "SwiftCardanoChain",
    platforms: [
      .iOS(.v18), // bumped from v17: depends on swift-cardano-utils, now iOS 18
      .macOS(.v15),
      .watchOS(.v11), // bumped from v10: swift-utxorpc (grpc-swift 2) needs watchOS 11
      .tvOS(.v18), // bumped from v16: swift-utxorpc (grpc-swift 2) needs tvOS 18
      .visionOS(.v2),
    ],
    products: [
        .library(
            name: "SwiftCardanoChain",
            targets: ["SwiftCardanoChain"]),
    ],
    traits: [
        .trait(
            name: "CLIBackends",
            description: "cardano-cli & node-socket chain backends. Pulls SwiftCardanoUtils (tuist/Command, subprocess) — macOS/Linux only. Off by default; wallets use the Blockfrost/Koios/Ogmios backends instead.",
            enabledTraits: ["NodeSocket"]
        ),
        .trait(
            name: "NodeSocket",
            description: "The node-socket chain backend alone, without SwiftCardanoUtils, for apps that also target iOS or visionOS: it builds on macOS and Linux and is left out elsewhere."
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Kingpin-Apps/swift-cardano-core.git", from: "0.12.0"),
        // Linked only when the CLIBackends trait is on (see the target's dependencies below);
        // SwiftCardanoUtils declares no traits of its own, so nothing else needs enabling.
        .package(url: "https://github.com/Kingpin-Apps/swift-cardano-utils.git", from: "0.5.14"),
        .package(url: "https://github.com/Kingpin-Apps/swift-blockfrost-api.git", from: "0.5.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-handles-api.git", from: "0.1.3"),
        .package(url: "https://github.com/Kingpin-Apps/swift-iagon-insight-api.git", from: "0.4.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-nexus-api.git", from: "0.1.3"),
        .package(url: "https://github.com/Kingpin-Apps/swift-koios.git", from: "0.4.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-ogmios.git", from: "0.5.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-kupo.git", from: "0.3.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-utxorpc.git", from: "0.1.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-yaci-api.git", from: "0.3.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-cardano-network.git", from: "2.0.0"),
        .package(url: "https://github.com/Kingpin-Apps/swift-cardano-uplc.git", from: "0.10.0"),
        // Direct dep (was transitive via SwiftCardanoUtils, now trait-gated out): OfflineTransfer
        // uses FilePath. Apple package, iOS-safe.
        .package(url: "https://github.com/apple/swift-system.git", from: "1.8.1"),
        .package(url: "https://github.com/attaswift/BigInt.git", "5.7.0"..<"7.0.0"),
        // Tests only: an in-process gRPC transport for the UTxO RPC backend's fake server.
        .package(url: "https://github.com/grpc/grpc-swift-2.git", from: "2.4.4"),
    ],
    targets: [
        .target(
            name: "SwiftCardanoChain",
            dependencies: [
                .product(name: "SwiftCardanoCore", package: "swift-cardano-core"),
                // SwiftCardanoUtils is a macOS/Linux CLI toolkit (subprocess). Only the CardanoCLI
                // backend, and NodeSocket's CardanoConfig initializer, need it — pulled only when
                // CLIBackends is enabled. The Ogmios client backend uses SwiftOgmios directly (no utils).
                .product(name: "SwiftCardanoUtils", package: "swift-cardano-utils", condition: .when(traits: ["CLIBackends"])),
                .product(name: "SwiftBlockfrostAPI", package: "swift-blockfrost-api"),
                .product(name: "SwiftHandlesAPI", package: "swift-handles-api"),
                .product(name: "SwiftIagonInsightAPI", package: "swift-iagon-insight-api"),
                .product(name: "SwiftNexusAPI", package: "swift-nexus-api"),
                .product(name: "SwiftKoios", package: "swift-koios"),
                .product(name: "SwiftOgmios", package: "swift-ogmios"),
                .product(name: "SwiftKupo", package: "swift-kupo"),
                .product(name: "UTxORPC", package: "swift-utxorpc"),
                .product(name: "UTxORPCCardanoNode", package: "swift-utxorpc"),
                .product(name: "UTxORPCClient", package: "swift-utxorpc"),
                .product(name: "SwiftYaciAPI", package: "swift-yaci-api"),
                .product(name: "SwiftCardanoNetwork", package: "swift-cardano-network"),
                .product(name: "SwiftCardanoUPLC", package: "swift-cardano-uplc"),
                .product(name: "SystemPackage", package: "swift-system"),
                "BigInt",
            ],
            swiftSettings: [
                .define("CLIBACKENDS", .when(traits: ["CLIBackends"])),
                .define("NODESOCKET", .when(platforms: nodeSocketPlatforms, traits: ["NodeSocket"])),
            ]
        ),
        .testTarget(
            name: "SwiftCardanoChainTests",
            dependencies: [
                "SwiftCardanoChain",
                .product(name: "GRPCInProcessTransport", package: "grpc-swift-2"),
            ],
            resources: [
               .copy("data")
           ],
            swiftSettings: [
                .define("CLIBACKENDS", .when(traits: ["CLIBackends"])),
                .define("NODESOCKET", .when(platforms: nodeSocketPlatforms, traits: ["NodeSocket"])),
            ]
        ),
    ]
)
