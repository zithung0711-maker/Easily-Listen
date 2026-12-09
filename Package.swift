// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EasilyListen",
    platforms: [.iOS(.v17)],
    products: [
        .executable(name: "EasilyListen", targets: ["EasilyListen"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-collections.git", exact: "1.1.4"),
        .package(url: "https://github.com/b5i/YouTubeKit.git", exact: "2.8.0")
    ],
    targets: [
        .executableTarget(
            name: "EasilyListen",
            dependencies: [
                .product(name: "OrderedCollections", package: "swift-collections"),
                .product(name: "YouTubeKit", package: "YouTubeKit")
            ],
            path: "Sources/EasilyListen",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
