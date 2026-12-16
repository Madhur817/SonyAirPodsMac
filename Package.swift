// swift-tools-version:5.7
//
// Standalone package for the Bluetooth-independent protocol core, so the MDR
// framing / ACK state machine / command payloads can be tested with
// `swift test` on any Mac or Linux box. The app itself is built from the
// Xcode project (see project.yml).
//
import PackageDescription

let package = Package(
    name: "OpenSoundLink",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SonyMDRCore", targets: ["SonyMDRCore"])
    ],
    targets: [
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
