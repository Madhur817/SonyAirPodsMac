// swift-tools-version:5.7
//
// Standalone package for the parts of the app that don't need AppKit or
// IOBluetooth, so they can be tested with `swift test` on any Mac or Linux
// box: the brand-neutral headset model, each brand's protocol core (Sony MDR:
// framing, ACK state machine, command payloads, device session; OPPO /
// OnePlus / realme; Nothing / CMF; Soundcore), the scene logic and scene
// automation built on them, the
// updater's version/release logic, its disk image and zip handling (tested
// against a real disk image when OSL_TEST_DMG names one) and the "Move to
// Applications" decision.
// The app itself is built from the Xcode project (see project.yml).
//
import PackageDescription

let package = Package(
    name: "OpenSoundLink",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UpdateCore", targets: ["UpdateCore"]),
        .library(name: "HeadsetCore", targets: ["HeadsetCore"])
    ],
    targets: [
        .target(
            name: "UpdateCore",
            path: "OpenSoundLink/Updates",
            // The controller and its settings view need AppKit/SwiftUI; they're built by the app target.
            // UpdatePackage.swift (mount, copy, verify) needs only Foundation and Security.
            exclude: ["UpdateController.swift", "UpdatesSettingsSection.swift", "ApplicationMover.swift"],
            sources: ["UpdateVersion.swift", "InstallLocation.swift", "UpdatePackage.swift"]
        ),
        .testTarget(
            name: "UpdateCoreTests",
            dependencies: ["UpdateCore"],
            path: "Tests/UpdateCoreTests"
        ),
        .target(
            // Everything about headsets that doesn't need AppKit, SwiftUI,
            // Combine or IOBluetooth: the brand-neutral model and drivers
            // (Brands/Common), each brand's protocol core (Brands/Sony,
            // Brands/OPPO, Brands/Nothing, Brands/Soundcore), and the scene logic and scene automation built
            // on them. The path is the whole app folder so those can live
            // next to their app code; only `sources` is built, the rest is
            // built by the app target. Add new top-level items to `exclude`,
            // or SwiftPM warns about them.
            name: "HeadsetCore",
            path: "OpenSoundLink",
            exclude: ["App", "Models", "UI", "Updates", "Utilities", "Assets.xcassets", "Info.plist",
                      "OpenSoundLink.entitlements", "Bluetooth", "Scenes/SceneStore.swift",
                      "Automation/AutomationController.swift", "Automation/ShortcutsActions.swift",
                      "Automation/SceneRulesSection.swift"],
            sources: ["Brands", "Scenes/SoundScene.swift", "Automation/SceneAutomation.swift",
                      "Automation/AutomationURL.swift"]
        ),
        .testTarget(
            // Sony protocol, session, scene and automation tests (also built
            // by the Xcode test target).
            name: "OpenSoundLinkTests",
            dependencies: ["HeadsetCore"],
            path: "Tests/OpenSoundLinkTests"
        ),
        .testTarget(
            // OPPO / OnePlus / realme, Nothing / CMF, Soundcore and brand-neutral tests.
            name: "HeadsetCoreTests",
            dependencies: ["HeadsetCore"],
            path: "Tests/HeadsetCoreTests"
        )
    ]
)
