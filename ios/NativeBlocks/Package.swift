// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldNativeBlocks",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "TextFoldNativeBlocks", targets: ["TextFoldNativeBlocks"])],
    dependencies: [.package(path: "../Import")],
    targets: [
        .target(name: "TextFoldNativeBlocks"),
        .testTarget(
            name: "TextFoldNativeBlocksTests",
            dependencies: ["TextFoldNativeBlocks", .product(name: "TextFoldImport", package: "Import")],
            resources: [.copy("Fixtures")]
        ),
    ]
)
