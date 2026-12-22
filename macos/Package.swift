// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-remote",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RemoteCore", targets: ["RemoteCore"])],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        .target(name: "RemoteCore", dependencies: [.product(name: "NovrinKit", package: "novrin-kit")]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
    ],
    swiftLanguageModes: [.v6]
)
