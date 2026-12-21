// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BoazKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "BoazKit", targets: ["BoazKit"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
        .package(url: "https://github.com/huggingface/swift-transformers.git", revision: "402a8a1105f52038b0949d9596981fc9e32bed17"),
    ],
    targets: [
        .target(name: "BoazKit", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "Tokenizers", package: "swift-transformers"),
        ]),
        .testTarget(name: "BoazKitTests", dependencies: [
            "BoazKit",
            .product(name: "GRDB", package: "GRDB.swift"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
        ]),
        .testTarget(name: "HebrewSimulatorProof", dependencies: ["BoazKit"],
                    path: "Tests/HebrewSimulatorProof", resources: [.copy("Fixtures")]),
    ]
)
