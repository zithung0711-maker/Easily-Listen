// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EasilyListen",
    platforms: [.iOS(.v17)],
    products: [
        .executable(name: "EasilyListen", targets: ["EasilyListen"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-collections.git", exact: "1.1.4")
    ],
    targets: [
        .executableTarget(
            name: "EasilyListen",
            dependencies: [
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/EasilyListen",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
