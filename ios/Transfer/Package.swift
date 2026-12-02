// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldTransfer",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldTransfer", targets: ["TextFoldTransfer"])],
    targets: [
        .target(name: "TextFoldTransfer"),
        .testTarget(name: "TextFoldTransferTests", dependencies: ["TextFoldTransfer"]),
    ]
)
