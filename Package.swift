// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MinimalistViewer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MinimalistViewer", targets: ["MinimalistViewer"])
    ],
    targets: [
        .executableTarget(
            name: "MinimalistViewer",
            path: "Sources/MinimalistViewer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalFX"),
                .linkedFramework("MetalPerformanceShaders"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
