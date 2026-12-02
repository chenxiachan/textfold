// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldSourcesImport",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldSourcesImport", targets: ["TextFoldSourcesImport"])],
    targets: [
        .target(name: "TextFoldSourcesImport"),
        .testTarget(
            name: "TextFoldSourcesImportTests",
            dependencies: ["TextFoldSourcesImport"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
