// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ConverterCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ConverterCore", targets: ["ConverterCore"]),
        .executable(name: "edgewheel", targets: ["edgewheel"]),
    ],
    targets: [
        .target(name: "ConverterCore"),
        .executableTarget(name: "edgewheel", dependencies: ["ConverterCore"]),
        .testTarget(name: "ConverterCoreTests", dependencies: ["ConverterCore"]),
    ]
)
