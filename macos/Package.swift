// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-remote",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NovrinRemote", targets: ["NovrinRemote"]),
        .library(name: "RemoteCore", targets: ["RemoteCore"])],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        .target(name: "RemoteCore", dependencies: [.product(name: "NovrinKit", package: "novrin-kit")]),
        .executableTarget(name: "NovrinRemote", dependencies: ["RemoteCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit")]),
        .testTarget(name: "NovrinRemoteTests", dependencies: ["NovrinRemote"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
    ],
    swiftLanguageModes: [.v6]
)
