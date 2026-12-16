// swift-tools-version:5.7
//
// Standalone package for the parts of the app that don't need AppKit or
// IOBluetooth, so they can be tested with `swift test` on any Mac or Linux
// box: the MDR protocol core (framing, ACK state machine, command payloads,
// device session), the updater's version/release logic and the
// "Move to Applications" decision. The app itself is
// built from the Xcode project (see project.yml).
//
import PackageDescription

let package = Package(
    name: "OpenSoundLink",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UpdateCore", targets: ["UpdateCore"]),
        .library(name: "SonyMDRCore", targets: ["SonyMDRCore"])
    ],
    targets: [
        .target(
            name: "UpdateCore",
            path: "OpenSoundLink/Updates",
            // The controller and its settings view need AppKit/SwiftUI; they're built by the app target.
            exclude: ["UpdateController.swift", "UpdatesSettingsSection.swift", "ApplicationMover.swift"],
            sources: ["UpdateVersion.swift", "InstallLocation.swift"]
        ),
        .testTarget(
            name: "UpdateCoreTests",
            dependencies: ["UpdateCore"],
            path: "Tests/UpdateCoreTests"
        ),
        .target(
            name: "SonyMDRCore",
            path: "OpenSoundLink/Bluetooth",
            // The manager needs IOBluetooth (macOS only); it's built by the app target.
            exclude: ["SonyBluetoothManager.swift"],
            sources: ["SonyCommandDefinitions.swift", "SonyProtocolEngine.swift", "SonyDeviceSession.swift"]
        ),
        .testTarget(
            name: "SonyMDRCoreTests",
            dependencies: ["SonyMDRCore"],
            path: "Tests/OpenSoundLinkTests"
        )
    ]
)
