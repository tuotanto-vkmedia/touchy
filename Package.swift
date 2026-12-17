// swift-tools-version: 6.0
import PackageDescription

// Touchy — a user-space touchscreen driver for USB HID multi-touch monitors.
//
// TouchCore   pure Swift (Foundation only): descriptor parser, decoder, frame
//             assembler, geometry, gesture engine. Swift 6 language mode.
// CRing       tiny C lock-free SPSC ring used to move diagnostics off the hot path.
// TouchyHID IOKit helpers shared by the app and the CLI.
// Touchy    the menu-bar app.
// touchy-cli list / descriptor / record / replay / bench / capture-gestures.
let package = Package(
    name: "Touchy",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Touchy", targets: ["Touchy"]),
        .executable(name: "touchy-cli", targets: ["touchy-cli"]),
        .library(name: "TouchCore", targets: ["TouchCore"]),
    ],
    targets: [
        .target(name: "TouchCore"),
        .target(name: "CRing"),
        .target(
            name: "TouchyHID",
            dependencies: ["TouchCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .executableTarget(
            name: "Touchy",
            dependencies: ["TouchCore", "TouchyHID", "CRing"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("IOKit"), .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"), .linkedFramework("ServiceManagement"),
                .linkedFramework("QuartzCore"), .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "touchy-cli",
            dependencies: ["TouchCore", "TouchyHID"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ApplicationServices")]
        ),
        .testTarget(name: "TouchCoreTests", dependencies: ["TouchCore"]),
    ]
)
