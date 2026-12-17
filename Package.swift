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
        .package(url: "https://github.com/FluidInference/FluidUse.git", branch: "main")
    ],
    targets: [
        .executableTarget(
            name: "Helldive",
            dependencies: [
                .product(name: "FluidUse", package: "FluidUse")
            ],
            path: "Sources/Helldive",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreML"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Vision"),
                .linkedFramework("Carbon"),
            ]
        )
    ]
)
