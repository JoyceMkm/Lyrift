// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lyrift",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LyriftCore",
            targets: ["LyriftCore"]
        ),
        .executable(
            name: "Lyrift",
            targets: ["LyriftApp"]
        )
    ],
    targets: [
        .target(
            name: "LyriftCore",
            path: "Sources/LyriftCore"
        ),
        .executableTarget(
            name: "LyriftApp",
            dependencies: ["LyriftCore"],
            path: "Sources/LyriftApp"
        ),
        .testTarget(
            name: "LyriftCoreTests",
            dependencies: ["LyriftCore"],
            path: "Tests/LyriftCoreTests"
        ),
        .testTarget(
            name: "LyriftAppTests",
            dependencies: ["LyriftCore", "LyriftApp"],
            path: "Tests/LyriftAppTests"
        )
    ]
)
