// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldAnnotations",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldAnnotations", targets: ["TextFoldAnnotations"])],
    targets: [
        .target(name: "TextFoldAnnotations"),
        .testTarget(
            name: "TextFoldAnnotationsTests",
            dependencies: ["TextFoldAnnotations"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
