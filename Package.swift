// swift-tools-version:5.7
//
// Standalone package for the parts of the app that don't need AppKit or
// IOBluetooth, so they can be tested with `swift test` on any Mac or Linux
// box: the MDR protocol core (framing, ACK state machine, command payloads,
// device session) with the scene logic and scene automation built on it, the
// brand-neutral headset model with the OPPO / OnePlus / realme, Nothing / CMF
// and Soundcore protocol cores (not in the app's UI yet; see
// docs/multi-brand.md), the
// updater's version/release logic and the "Move to Applications" decision.
// The app itself is built from the Xcode project (see project.yml).
//
import PackageDescription

let package = Package(
    name: "OpenSoundLink",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UpdateCore", targets: ["UpdateCore"]),
        .library(name: "SonyMDRCore", targets: ["SonyMDRCore"]),
        .library(name: "HeadsetCore", targets: ["HeadsetCore"])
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
            // The whole app folder, so the scene logic can live in Scenes/;
            // only `sources` is built. Everything else needs AppKit, SwiftUI,
            // Combine or IOBluetooth and is built by the app target. Add new
            // top-level items to `exclude`, or SwiftPM warns about them.
            path: "OpenSoundLink",
            exclude: ["App", "Brands", "Models", "UI", "Updates", "Utilities", "Assets.xcassets", "Info.plist",
                      "OpenSoundLink.entitlements", "Bluetooth/SonyBluetoothManager.swift", "Scenes/SceneStore.swift",
                      "Automation/AutomationController.swift", "Automation/ShortcutsActions.swift",
                      "Automation/SceneRulesSection.swift"],
            sources: ["Bluetooth/SonyCommandDefinitions.swift", "Bluetooth/SonyProtocolEngine.swift",
                      "Bluetooth/SonyDeviceSession.swift", "Scenes/SoundScene.swift",
                      "Automation/SceneAutomation.swift", "Automation/AutomationURL.swift"]
        ),
        .testTarget(
            name: "SonyMDRCoreTests",
            dependencies: ["SonyMDRCore"],
            path: "Tests/OpenSoundLinkTests"
        ),
        .target(
            // Brand-neutral headset types (Brands/Common) and the protocol
            // cores: OPPO / OnePlus / realme (Brands/OPPO), Nothing / CMF
            // (Brands/Nothing). Foundation-only.
            name: "HeadsetCore",
            path: "OpenSoundLink/Brands"
        ),
        .testTarget(
            name: "HeadsetCoreTests",
            dependencies: ["HeadsetCore"],
            path: "Tests/HeadsetCoreTests"
        )
    ]
)
