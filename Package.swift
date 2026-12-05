// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NodeNook",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NodeNook", targets: ["NodeNook"]),
        .executable(name: "NodeNookAskpass", targets: ["NodeNookAskpass"]),
        .library(name: "NodeNookCore", targets: ["NodeNookCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.11.2")
    ],
    targets: [
        .target(name: "NodeNookCore", resources: [.process("Resources")]),
        .executableTarget(name: "NodeNook", dependencies: ["NodeNookCore", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .executableTarget(name: "NodeNookAskpass", dependencies: ["NodeNookCore"]),
        .testTarget(name: "NodeNookCoreTests", dependencies: ["NodeNookCore"])
    ]
)
