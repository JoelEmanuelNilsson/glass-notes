// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GlassNotes",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "GlassNotesCore", targets: ["GlassNotesCore"]),
        .executable(name: "GlassNotes", targets: ["GlassNotesApp"]),
    ],
    targets: [
        .target(
            name: "GlassNotesCore",
            path: "Sources/GlassNotesCore"
        ),
        .executableTarget(
            name: "GlassNotesApp",
            dependencies: ["GlassNotesCore"],
            path: "Sources/GlassNotesApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(
            name: "GlassNotesCoreTests",
            dependencies: ["GlassNotesCore"],
            path: "Tests/GlassNotesCoreTests"
        ),
    ]
)
