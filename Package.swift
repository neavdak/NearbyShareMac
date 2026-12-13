// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NearbyShareMac",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "NearbyShareCore",
            targets: ["NearbyShareCore"]
        ),
        .executable(
            name: "NearbyShareMac",
            targets: ["NearbyShareMac"]
        )
    ],
    targets: [
        .target(
            name: "NearbyShareCore",
            path: "Sources/NearbyShareCore"
        ),
        .executableTarget(
            name: "NearbyShareMac",
            dependencies: ["NearbyShareCore"],
            path: "Sources/NearbyShareMac"
        ),
        .testTarget(
            name: "NearbyShareCoreTests",
            dependencies: ["NearbyShareCore"],
            path: "Tests/NearbyShareCoreTests"
        )
    ]
)
