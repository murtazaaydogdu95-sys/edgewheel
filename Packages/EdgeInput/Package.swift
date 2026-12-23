// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EdgeInput",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "EdgeInput", targets: ["EdgeInputCore", "CMultitouch"]),
    ],
    targets: [
        // Thin C bridge to the private MultitouchSupport framework, loaded with dlopen.
        .target(name: "CMultitouch"),
        // Pure gesture logic: touches in, actions out. No AppKit.
        .target(name: "EdgeInputCore"),
        .testTarget(name: "EdgeInputCoreTests", dependencies: ["EdgeInputCore"]),
    ]
)
