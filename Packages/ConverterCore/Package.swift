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
        // Encoders macOS doesn't have; see each folder's VENDORED.md.
        // Optimised in debug builds too: unoptimised they are many times slower.
        .target(name: "CWebP", exclude: ["COPYING", "PATENTS", "VENDORED.md"],
                cSettings: [.headerSearchPath("."), .define("NDEBUG"), .unsafeFlags(["-O2"])]),
        .target(name: "CLame", exclude: ["COPYING", "LICENSE", "VENDORED.md"],
                cSettings: [.headerSearchPath("."), .define("HAVE_CONFIG_H"), .define("NDEBUG"), .unsafeFlags(["-O2", "-w"])]),
        .target(name: "ConverterCore", dependencies: ["CWebP", "CLame"]),
        .executableTarget(name: "edgewheel", dependencies: ["ConverterCore"]),
        .testTarget(name: "ConverterCoreTests", dependencies: ["ConverterCore"]),
    ]
)
