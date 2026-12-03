// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MediaConverter",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MediaConverter", targets: ["MediaConverter"]),
        .executable(name: "mediaconvert", targets: ["mediaconvert"]),
    ],
    targets: [
        // Conversion engine shared by the app and the command-line tool.
        .target(name: "ConverterCore"),
        // SwiftUI desktop app.
        .executableTarget(name: "MediaConverter", dependencies: ["ConverterCore"]),
        // Command-line front end, bundled inside the app.
        .executableTarget(name: "mediaconvert", dependencies: ["ConverterCore"]),
    ]
)
