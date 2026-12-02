// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldDuoLayout",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "TextFoldDuoLayout", targets: ["TextFoldDuoLayout"])],
    targets: [
        .target(name: "TextFoldDuoLayout"),
        .testTarget(name: "TextFoldDuoLayoutTests", dependencies: ["TextFoldDuoLayout"])
    ]
)
