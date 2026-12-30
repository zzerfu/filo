// swift-tools-version: 5.10
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let rustLibDir = "\(packageDir)/Rust/filo-disk-rs/target/release"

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
            name: "CFiloDiskRust",
            path: "Filo/CFiloDiskRust",
            publicHeadersPath: "include"
        ),
        .target(
            name: "FiloCore",
            dependencies: ["CFiloDiskRust"],
            path: "Filo/Core",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("PDFKit"),
                .linkedLibrary("compression"),
                .linkedLibrary("z"),
                .linkedLibrary("bz2"),
                .unsafeFlags(["-L\(rustLibDir)", "-lfilo_disk_rs"])
            ]
        ),
        .executableTarget(
            name: "Filo",
            dependencies: ["FiloCore"],
            path: "Filo",
            exclude: [
                "Core",
                "CFiloDiskRust",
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
