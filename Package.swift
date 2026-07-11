// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HairGuard",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "HairGuard",
            path: "Sources/HairGuard"
        )
    ]
)
