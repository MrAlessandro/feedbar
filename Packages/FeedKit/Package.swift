// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeedKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FeedKit", targets: ["FeedKit"]),
    ],
    targets: [
        .target(name: "FeedKit"),
        .testTarget(
            name: "FeedKitTests",
            dependencies: ["FeedKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
