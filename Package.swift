// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Temoto",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "TemotoCore",
            targets: ["TemotoCore"]
        ),
        .executable(
            name: "Temoto",
            targets: ["Temoto"]
        )
    ],
    targets: [
        .target(
            name: "CTemotoBridge",
            path: "Sources/CTemotoBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit")
            ]
        ),
        .target(
            name: "TemotoCore",
            dependencies: ["CTemotoBridge"],
            path: "Sources/TemotoCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ColorSync"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "Temoto",
            dependencies: ["TemotoCore"],
            path: "Sources/Temoto",
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "TemotoCoreTests",
            dependencies: ["TemotoCore"],
            path: "Tests/TemotoCoreTests"
        )
    ]
)
