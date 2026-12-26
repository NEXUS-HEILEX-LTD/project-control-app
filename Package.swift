// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "ProjectControl",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ProjectControlCore",
            targets: ["ProjectControlCore"]
        ),
        .executable(
            name: "ProjectControl",
            targets: ["ProjectControlApp"]
        ),
        .executable(
            name: "project-control-mcp",
            targets: ["ProjectControlMCP"]
        ),
        .executable(
            name: "ProjectControlPerformanceHarness",
            targets: ["ProjectControlPerformanceHarness"]
        )
    ],
    dependencies: [
        .package(
            url: "https://github.com/groue/GRDB.swift.git",
            exact: "7.10.0"
        )
    ],
    targets: [
        .target(
            name: "ProjectControlCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "ProjectControlApp",
            dependencies: ["ProjectControlCore"]
        ),
        .executableTarget(
            name: "ProjectControlMCP",
            dependencies: ["ProjectControlCore"]
        ),
        .executableTarget(
            name: "ProjectControlPerformanceHarness",
            dependencies: ["ProjectControlCore"],
            path: "Scripts/PerformanceHarness/Sources/ProjectControlPerformanceHarness"
        ),
        .testTarget(
            name: "ProjectControlCoreTests",
            dependencies: [
                "ProjectControlCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "ProjectControlAppTests",
            dependencies: ["ProjectControlApp", "ProjectControlCore"]
        )
    ],
    swiftLanguageModes: [.v6]
)
