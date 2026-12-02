// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldZotero",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldZotero", targets: ["TextFoldZotero"])],
    targets: [
        .target(name: "TextFoldZotero"),
        .testTarget(name: "TextFoldZoteroTests", dependencies: ["TextFoldZotero"]),
    ]
)
