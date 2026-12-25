// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Fovea",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FoveaCore",
            targets: ["FoveaCore"]
        ),
        .executable(
            name: "Fovea",
            targets: ["Fovea"]
        ),
        .executable(
            name: "foveactl",
            targets: ["foveactl"]
        )
    ],
    targets: [
        .target(
            name: "CFoveaBridge",
            path: "Sources/CFoveaBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit")
            ]
        ),
        .target(
            name: "FoveaCore",
            dependencies: ["CFoveaBridge"],
            path: "Sources/FoveaCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ColorSync"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "Fovea",
            dependencies: ["FoveaCore"],
            path: "Sources/Fovea",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AppIntents")
            ]
        ),
        .executableTarget(
            name: "foveactl",
            dependencies: ["FoveaCore"],
            path: "Sources/foveactl"
        ),
        .testTarget(
            name: "FoveaCoreTests",
            dependencies: ["FoveaCore"],
            path: "Tests/FoveaCoreTests"
        )
    ]
)
