//
//  ShortcutsActions.swift
//  OpenSoundLink
//
//  Actions for the Shortcuts app (App Intents, macOS 13): Apply Scene, Set
//  Sound Mode and Get Battery Levels. They run inside the app, without
//  opening a window; Shortcuts launches the app if it isn't running. The
//  work is done by AutomationController, like the URL scheme's.
//

import AppIntents
import Foundation

// MARK: - Scene entity

/// A saved scene, as Shortcuts lists it.
struct SceneEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static var defaultQuery = SceneEntityQuery()

    let id: UUID
    let name: String
    let summary: String

    init(_ scene: SoundScene) {
        id = scene.id
        name = scene.name
        summary = scene.summary
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(summary)")
    }
}

/// Reads the saved scenes straight from UserDefaults, so it works on any
/// thread and before the app has finished launching.
struct SceneEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [SceneEntity] {
        let library = SceneLibrary.load(from: .standard)
        return identifiers.compactMap { library.scene(withID: $0) }.map(SceneEntity.init)
    }

    func entities(matching string: String) async throws -> [SceneEntity] {
        SceneLibrary.load(from: .standard).scenes
            .filter { $0.name.localizedCaseInsensitiveContains(string) }
            .map(SceneEntity.init)
    }

    func suggestedEntities() async throws -> [SceneEntity] {
        SceneLibrary.load(from: .standard).scenes.map(SceneEntity.init)
    }
}

// MARK: - Sound mode

enum SoundModeOption: String, AppEnum {
    case noiseCancelling
    case ambientSound
    case off

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Sound Mode"
    static var caseDisplayRepresentations: [SoundModeOption: DisplayRepresentation] = [
        .noiseCancelling: "Noise Cancelling",
        .ambientSound: "Ambient Sound",
        .off: "Off",
    ]

    var soundMode: SoundMode {
        switch self {
        case .noiseCancelling: return .noiseCancelling
        case .ambientSound: return .ambientSound
        case .off: return .off
        }
    }
}

// MARK: - Actions

struct ApplySceneIntent: AppIntent {
    static var title: LocalizedStringResource = "Apply Scene"
    static var description = IntentDescription("Applies one of your saved scenes to the connected headphones.")

    @Parameter(title: "Scene")
    var scene: SceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$scene)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let controller = try await IntentSupport.controller()
        let message = try controller.perform(.applyScene(name: scene.id.uuidString)).get()
        return .result(dialog: "\(message)")
    }
}

struct SetSoundModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Sound Mode"
    static var description = IntentDescription(
        "Switches the connected headphones to Noise Cancelling, Ambient Sound or Off.")

    @Parameter(title: "Sound Mode", default: .noiseCancelling)
    var mode: SoundModeOption

    @Parameter(title: "Ambient Level",
               description: "1 to 20, for Ambient Sound. Leave it empty to keep the current level.")
    var ambientLevel: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Set sound mode to \(\.$mode)") {
            \.$ambientLevel
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let controller = try await IntentSupport.controller()
        let command: AutomationCommand
        if mode == .ambientSound, let level = ambientLevel {
            command = .setAmbientLevel(min(max(level, SonyCommand.ambientLevelRange.lowerBound),
                                           SonyCommand.ambientLevelRange.upperBound))
        } else {
            command = .setSoundMode(mode.soundMode)
        }
        let message = try controller.perform(command).get()
        return .result(dialog: "\(message)")
    }
}

struct GetBatteryLevelsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Battery Levels"
    static var description = IntentDescription(
        "Returns the battery levels of the connected headphones, such as “Left 80%, Right 75%, Case 40%”.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let controller = try await IntentSupport.controller()
        let state = controller.state
        guard state.isDeviceConnected else {
            throw AutomationController.Failure(message: "No headphones are connected.")
        }
        func describe(_ label: String?, _ reading: BatteryReading?) -> String? {
            guard let reading = reading else { return nil }
            let level = "\(reading.level)%" + (reading.isCharging ? " (charging)" : "")
            return label.map { "\($0) \(level)" } ?? level
        }
        let parts = [describe("Left", state.leftBattery), describe("Right", state.rightBattery),
                     describe("Case", state.caseBattery)].compactMap { $0 }
        let text = parts.isEmpty ? describe(nil, state.primaryBattery) : parts.joined(separator: ", ")
        guard let text = text else {
            throw AutomationController.Failure(message: "The headphones haven't reported their battery yet.")
        }
        return .result(value: text, dialog: "\(state.displayName): \(text)")
    }
}

// MARK: - Support

@MainActor
private enum IntentSupport {
    /// The running app's controller, once the app has finished launching
    /// and (if it can within a few seconds) the headset has connected.
    static func controller() async throws -> AutomationController {
        let deadline = Date().addingTimeInterval(3)
        while AutomationController.shared == nil && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let controller = AutomationController.shared else {
            throw AutomationController.Failure(message: "\(AppInfo.name) isn't ready yet. Try again in a moment.")
        }
        _ = await controller.waitForHeadset()
        return controller
    }
}
