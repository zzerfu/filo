// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Filo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "FiloCore", targets: ["FiloCore"]),
        .executable(name: "Filo", targets: ["Filo"])
    ],
    targets: [
        .target(
            name: "FiloCore",
            path: "Filo/Core",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("PDFKit"),
                .linkedLibrary("z")
            ]
        ),
        .executableTarget(
            name: "Filo",
            dependencies: ["FiloCore"],
            path: "Filo",
            exclude: [
                "Core",
                "App/Filo.entitlements",
                "Resources/Info.plist"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Quartz"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("PDFKit"),
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("WebKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "FiloTests",
            dependencies: ["FiloCore"],
            path: "Tests/FiloTests"
        )
    ]
)
