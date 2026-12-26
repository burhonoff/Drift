// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DriftKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DriftKit", targets: ["DriftCore", "DriftMeasurement", "DriftStorage", "DriftEngine"])
    ],
    targets: [
        .target(name: "DriftCore"),
        .target(name: "DriftMeasurement", dependencies: ["DriftCore"]),
        .target(name: "DriftStorage", dependencies: ["DriftCore"]),
        .target(name: "DriftEngine", dependencies: ["DriftCore", "DriftMeasurement", "DriftStorage"]),
        .testTarget(
            name: "DriftKitTests",
            dependencies: ["DriftCore", "DriftMeasurement", "DriftStorage", "DriftEngine"],
            // Тесты читают примеры прямо из папки с исходниками.
            exclude: ["Fixtures"]
        ),
    ]
)
