// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Copycat",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "SingleWorkspaceCore", targets: ["SingleWorkspaceCore"]),
        .executable(name: "Copycat", targets: ["SingleWorkspaceApp"])
    ],
    targets: [
        .target(
            name: "SingleWorkspaceCore",
            path: "Sources/SingleWorkspaceCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "SingleWorkspaceApp",
            dependencies: ["SingleWorkspaceCore"],
            path: "Sources/SingleWorkspaceApp",
            resources: [
                .copy("Resources/Fonts"),
                .copy("Resources/CopycatMark.png")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreText"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "SingleWorkspaceCoreTests",
            dependencies: ["SingleWorkspaceCore"],
            path: "Tests/SingleWorkspaceCoreTests"
        ),
        .testTarget(
            name: "SingleWorkspaceAppTests",
            dependencies: ["SingleWorkspaceApp", "SingleWorkspaceCore"],
            path: "Tests/SingleWorkspaceAppTests"
        )
    ]
)
