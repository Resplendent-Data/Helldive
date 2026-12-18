// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Helldive",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Helldive", targets: ["Helldive"])
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidUse.git", branch: "main"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.12.0"),
    ],
    targets: [
        .executableTarget(
            name: "Helldive",
            dependencies: [
                .product(name: "FluidUse", package: "FluidUse"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/Helldive",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreML"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Vision"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(
            name: "HelldiveTests",
            dependencies: ["Helldive"],
            path: "Tests/HelldiveTests"
        ),
    ]
)
