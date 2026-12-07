// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskSnap",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DeskSnapCore", targets: ["DeskSnapCore"]),
        .executable(name: "DeskSnap", targets: ["DeskSnap"]),
        .executable(name: "DeskSnapTestRunner", targets: ["DeskSnapTestRunner"])
    ],
    targets: [
        .target(
            name: "DeskSnapCore",
            path: "Sources/DeskSnapCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "DeskSnap",
            dependencies: ["DeskSnapCore"],
            path: "Sources/DeskSnap",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "DeskSnapTestRunner",
            dependencies: ["DeskSnapCore"],
            path: "Tests/DeskSnapTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
