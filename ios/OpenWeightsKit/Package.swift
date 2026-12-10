// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenWeightsKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "OpenWeightsKit", targets: ["OpenWeightsKit"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "OpenWeightsKit",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("CatalogData")]
        ),
        .testTarget(
            name: "OpenWeightsKitTests",
            dependencies: ["OpenWeightsKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
