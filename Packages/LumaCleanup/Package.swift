// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LumaCleanup",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LumaCleanup", targets: ["LumaCleanup"])
    ],
    dependencies: [
        .package(path: "../LumaCore"),
        .package(path: "../LumaSupport"),
        .package(path: "../LumaSystem")
    ],
    targets: [
        .target(name: "LumaCleanup", dependencies: ["LumaCore", "LumaSupport", "LumaSystem"]),
        .testTarget(name: "LumaCleanupTests", dependencies: ["LumaCleanup"])
    ]
)
