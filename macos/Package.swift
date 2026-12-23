// swift-tools-version: 6.0
import Foundation
import PackageDescription

// The Zig build installs libdavinci_client.a next to the package. Resolve it
// from the manifest's own location so every SwiftPM invocation, from any
// working directory, links the archive that `zig build` just produced.
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let clientLibraryDirectory = packageDirectory
    .appendingPathComponent("../zig-out/lib", isDirectory: true)
    .standardizedFileURL.path

let package = Package(
    name: "daVinci",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "daVinci", targets: ["DaVinci"]),
        .executable(name: "davinci-app-test", targets: ["DaVinciTest"]),
    ],
    targets: [
        .target(
            name: "CDavinci",
            path: "Sources/CDavinci",
            publicHeadersPath: "include",
            linkerSettings: [
                .unsafeFlags(["-L", clientLibraryDirectory]),
                .linkedLibrary("davinci_client"),
            ]
        ),
        .target(
            name: "TerminalView",
            path: "Sources/TerminalView",
            exclude: ["Tests", "run-tests.sh", "MetalTerminalRenderer.swift", "InstancedDrawPlanner.swift", "README.md", "Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "Input",
            path: "Sources/Input",
            exclude: ["Tests", "run-tests.sh", "README.md"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "TerminalBridge",
            dependencies: ["CDavinci", "TerminalView"],
            path: "Sources/TerminalBridge",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "Workspace",
            path: "Sources/Workspace",
            exclude: ["Tests", "run-tests.sh", "README.md"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "DaVinciKit",
            dependencies: ["CDavinci", "TerminalView", "Input", "TerminalBridge", "Workspace"],
            path: "Sources/DaVinciKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "BrowserPane",
            path: "Sources/BrowserPane",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "DaVinci",
            dependencies: ["DaVinciKit"],
            path: "Sources/DaVinci",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "DaVinciTest",
            dependencies: ["CDavinci", "DaVinciKit", "BrowserPane", "Workspace"],
            path: "Sources/DaVinciTest",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
