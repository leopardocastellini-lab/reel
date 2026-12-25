// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReelCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ReelCore", targets: ["ReelCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "ReelCore", dependencies: ["CSQLite"]),
        .testTarget(name: "ReelCoreTests", dependencies: ["ReelCore"]),
    ]
)
