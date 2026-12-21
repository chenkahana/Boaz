// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TokenizerProbe",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/huggingface/swift-transformers.git",
                            revision: "402a8a1105f52038b0949d9596981fc9e32bed17")],
    targets: [.executableTarget(name: "TokenizerProbe", dependencies: [
        .product(name: "Tokenizers", package: "swift-transformers"),
    ])]
)
