// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Murmur",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        .target(name: "ObjCSupport", path: "Sources/ObjCSupport"),
        .executableTarget(
            name: "Murmur",
            dependencies: [
                "ObjCSupport",
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/Murmur"
        ),
    ]
)
