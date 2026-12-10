// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CloutKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "CloutKit", targets: ["CloutKit"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "CloutKit",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("CatalogData")]
        ),
        .testTarget(
            name: "CloutKitTests",
            dependencies: ["CloutKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
