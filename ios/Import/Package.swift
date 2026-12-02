// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldImport",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldImport", targets: ["TextFoldImport"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21")],
    targets: [
        .target(name: "TextFoldImport", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "TextFoldImportTests", dependencies: ["TextFoldImport"], resources: [.copy("Fixtures")]),
    ]
)
