//
//  SonyHeadsetSnapshot.swift
//  OpenSoundLink
//
//  How a Sony headset looks through the brand-neutral model: the mapping
//  from `SonyDeviceStatus` to `HeadsetSnapshot`, and the Sony settings no
//  other brand has, listed as `HeadsetSetting` extras with stable ids.
//
//  Pure functions of the status; Foundation-only and unit-tested.
//

import Foundation

// MARK: - Modes and forms

extension SoundMode {
    /// Noise Cancelling → `.noiseCancelling`, Ambient Sound →
    /// `.transparency`, Off → `.off`. Sony's ambient level and Focus on
    /// Voice are extras, not levels.
    var headsetSelection: HeadsetNoiseSelection {
        switch self {
        case .noiseCancelling: return .noiseCancelling
        case .ambientSound: return .transparency
        case .off: return .off
        }
    }

    /// The Sony mode for a brand-neutral selection (its level is ignored);
    /// nil for a mode Sony doesn't have (`.adaptive`).
    init?(_ selection: HeadsetNoiseSelection) {
        switch selection.mode {
        case .noiseCancelling: self = .noiseCancelling
        case .transparency: self = .ambientSound
        case .off: self = .off
        case .adaptive: return nil
        }
    }
}

extension DeviceForm {
    var headsetForm: HeadsetForm {
        switch self {
        case .overEar: return .overEar
        case .earbuds: return .earbuds
        }
    }
}

extension BatteryReading {
    var headsetBattery: HeadsetBattery { HeadsetBattery(level: level, isCharging: isCharging) }
}

extension PlaybackControl {
    init(_ control: HeadsetPlaybackControl) {
        switch control {
        case .play: self = .play
        case .pause: self = .pause
        case .next: self = .nextTrack
        case .previous: self = .previousTrack
        }
    }
}

// MARK: - Snapshot

extension SonyDeviceStatus {

    /// EQ presets to offer: the ones the headset listed (else Sony's usual
    /// set), always including the current one.
    var equalizerPresetChoices: [EqualizerPresetInfo] {
        var list = equalizer?.presets ?? []
        if list.isEmpty {
            list = SonyEQPreset.selectable.map { EqualizerPresetInfo(id: $0.rawValue, name: $0.displayName) }
        }
        let current = currentEqualizerPresetID
        if !list.contains(where: { $0.id == current }) {
            list.append(EqualizerPresetInfo(id: current, name: EqualizerPresetInfo.displayName(for: current)))
        }
        return list
    }

    /// The EQ preset in use, by the headset's code.
    var currentEqualizerPresetID: UInt8 { equalizerPresetID ?? equalizerPreset.rawValue }

    /// Everything the brand-neutral UI shows, from this status. A feature the
    /// headset said it lacks is nil; one it hasn't answered for yet is shown,
    /// as the Sony UI does.
    func headsetSnapshot(deviceName: String) -> HeadsetSnapshot {
        var snapshot = HeadsetSnapshot(brand: .sony, deviceName: deviceName)
        snapshot.modelName = modelName.flatMap { $0.isEmpty ? nil : $0 }
        snapshot.form = form.headsetForm
        snapshot.isChannelOpen = isChannelOpen
        snapshot.isHandshakeComplete = isHandshakeComplete
        snapshot.isConnecting = isConnecting

        snapshot.batteries = HeadsetBatteries(single: battery?.headsetBattery,
                                              left: leftBattery?.headsetBattery,
                                              right: rightBattery?.headsetBattery,
                                              chargingCase: caseBattery?.headsetBattery)
        let modes = soundControl.supportedModes
        if !modes.isEmpty {
            snapshot.noiseControl = HeadsetNoiseControlState(
                options: modes.map(\.headsetSelection),
                current: modes.contains(soundMode) ? soundMode.headsetSelection : nil)
        }
        if supportsEqualizer != false {
            var state = HeadsetEqualizerState(
                presets: equalizerPresetChoices.map { HeadsetEqualizerPreset(id: $0.id, name: $0.name) },
                currentID: currentEqualizerPresetID)
            if let capability = equalizer, capability.bandCount > 0,
               let values = equalizerBands, values.count == capability.bandCount {
                state.bands = HeadsetEqualizerBands(labels: capability.bandLabels, range: capability.bandRange,
                                                    values: values)
            }
            snapshot.equalizer = state
        }
        snapshot.wear = wearingStatus.flatMap { $0.headsetWear(for: form) }
        snapshot.firmwareVersion = firmwareVersion.flatMap { $0.isEmpty ? nil : $0 }

        if let state = playbackState {
            snapshot.playback = state.headsetState
            snapshot.playbackControls = Set(HeadsetPlaybackControl.allCases)
        }
        if let volume = volume {
            snapshot.volume = HeadsetLevel(value: volume, range: SonyCommand.playbackVolumeRange)
        }
        if let modes = listeningModes {
            snapshot.soundStyle = HeadsetChoice(
                options: modes.map { HeadsetChoiceOption(id: $0.rawValue, title: $0.title) },
                currentID: listeningMode?.rawValue,
                unavailableIDs: Set(unavailableListeningModes.map(\.rawValue)),
                error: listeningModeError)
        }
        snapshot.extras = sonyExtras
        snapshot.lastError = lastError
        return snapshot
    }
}

extension WearingStatus {
    func headsetWear(for form: DeviceForm) -> HeadsetWearState? {
        switch (self, form) {
        case (.unknown, _): return nil
        case (.worn, .earbuds): return HeadsetWearState(leftInEar: true, rightInEar: true)
        case (.leftRemoved, .earbuds): return HeadsetWearState(leftInEar: false, rightInEar: true)
        case (.rightRemoved, .earbuds): return HeadsetWearState(leftInEar: true, rightInEar: false)
        case (.removed, .earbuds): return HeadsetWearState(leftInEar: false, rightInEar: false)
        case (.worn, .overEar): return HeadsetWearState(onHead: true)
        case (.removed, .overEar): return HeadsetWearState(onHead: false)
        case (.leftRemoved, .overEar), (.rightRemoved, .overEar): return nil
        }
    }
}

extension PlaybackState {
    var headsetState: HeadsetPlaybackState? {
        switch self {
        case .playing: return .playing
        case .paused: return .paused
        case .stopped: return .stopped
        case .unknown: return nil
        }
    }
}

// MARK: - Extras

/// Ids of Sony's own settings, as `HeadsetSetting` extras and in scenes.
enum SonySettingID {
    static let ambientLevel = "sony.ambientLevel"
    static let focusOnVoice = "sony.focusOnVoice"
    static let adaptiveAmbient = "sony.adaptiveAmbient"
    static let adaptiveSensitivity = "sony.adaptiveSensitivity"
    static let dsee = "sony.dsee"
    static let connectionPriority = "sony.connectionPriority"
    static let ncOptimizer = "sony.ncOptimizer"
    static let soundPressure = "sony.soundPressure"
    static let backgroundMusicRoom = "sony.backgroundMusicRoom"
    static let speakToChat = "sony.speakToChat"
    static let speakToChatSensitivity = "sony.speakToChat.sensitivity"
    static let speakToChatTimeout = "sony.speakToChat.timeout"
    static let speakToChatVoiceFocus = "sony.speakToChat.voiceFocus"
    static let voiceGuidance = "sony.voiceGuidance"
    static let voiceGuidanceVolume = "sony.voiceGuidanceVolume"
    static let leftButton = "sony.button.left"
    static let rightButton = "sony.button.right"
    static let ambientButtonCycle = "sony.ambientButtonCycle"
    static let touchSensor = "sony.touchSensor"
    static let autoPowerOff = "sony.autoPowerOff"
    static let autoPause = "sony.autoPause"
    static let pairingMode = "sony.pairingMode"
    /// Followed by the slot number in decimal: "sony.general.210".
    static let generalPrefix = "sony.general."

    static func general(slot: UInt8) -> String { generalPrefix + String(slot) }
}

private func choiceOptions<T: CaseIterable & Identifiable>(_ type: T.Type, title: (T) -> String) -> [HeadsetChoiceOption]
    where T.ID == UInt8 {
    type.allCases.map { HeadsetChoiceOption(id: String($0.id), title: title($0)) }
}

extension SonyDeviceStatus {

    /// The Sony settings no other brand has, as generic extras, in page
    /// order. Only the ones the headset reported (DSEE and Speak-to-Chat once
    /// it answered for them), so a scene saves only those.
    var sonyExtras: [HeadsetSetting] {
        var list: [HeadsetSetting] = []
        func add(_ id: String, _ title: String, _ page: HeadsetSettingsPage, _ value: HeadsetSettingValue) {
            list.append(HeadsetSetting(id: id, title: title, page: page, value: value))
        }

        // Sound
        if soundControl.supportedModes.contains(.ambientSound) {
            add(SonySettingID.ambientLevel, "Ambient Level", .sound,
                .level(ambientLevel, range: SonyCommand.ambientLevelRange))
            add(SonySettingID.focusOnVoice, "Focus on Voice", .sound, .toggle(focusOnVoice))
        }
        if let adaptive = adaptiveAmbient {
            add(SonySettingID.adaptiveAmbient, "Adaptive Ambient Sound", .sound, .toggle(adaptive))
        }
        if let sensitivity = adaptiveSensitivity {
            add(SonySettingID.adaptiveSensitivity, "Sensitivity", .sound,
                .choice(id: String(sensitivity.rawValue), options: choiceOptions(AdaptiveSensitivity.self) { $0.title }))
        }
        if let room = backgroundMusicRoom, listeningMode == .backgroundMusic {
            add(SonySettingID.backgroundMusicRoom, "Room", .sound,
                .choice(id: String(room.rawValue), options: choiceOptions(BGMRoomSize.self) { $0.title }))
        }
        if supportsDSEE == true {
            add(SonySettingID.dsee, "DSEE", .sound, .toggle(dseeEnabled))
        }
        if let priority = connectionPriority {
            add(SonySettingID.connectionPriority, "Bluetooth Connection Quality", .sound,
                .choice(id: String(priority.rawValue), options: choiceOptions(ConnectionPriority.self) { $0.title }))
        }
        if let optimizer = ncOptimizer {
            add(SonySettingID.ncOptimizer, "NC Optimizer", .sound,
                .action(progress: optimizer.phase.isRunning ? optimizer.phase.title : nil))
        }
        if let pressure = soundPressure {
            add(SonySettingID.soundPressure, "Sound Pressure", .sound,
                .reading(pressure.level.map { "\($0) dB" } ?? pressure.unavailableReason))
        }

        // Voice
        if supportsSpeakToChat == true {
            add(SonySettingID.speakToChat, "Speak-to-Chat", .voice, .toggle(speakToChatEnabled))
            if let options = speakToChatOptions {
                add(SonySettingID.speakToChatSensitivity, "Voice Detection Sensitivity", .voice,
                    .choice(id: String(options.sensitivity.rawValue),
                            options: choiceOptions(ChatSensitivity.self) { $0.title }))
                add(SonySettingID.speakToChatTimeout, "End Speak-to-Chat", .voice,
                    .choice(id: String(options.timeout.rawValue), options: choiceOptions(ChatTimeout.self) { $0.title }))
                if let focus = options.voiceFocus {
                    add(SonySettingID.speakToChatVoiceFocus, "Voice Focus", .voice, .toggle(focus))
                }
            }
        }
        if let guidance = voiceGuidance {
            add(SonySettingID.voiceGuidance, "Voice Guidance", .voice, .toggle(guidance))
        }
        if let volume = voiceGuidanceVolume {
            add(SonySettingID.voiceGuidanceVolume, "Voice Guidance Volume", .voice,
                .level(volume, range: SonyCommand.voiceGuidanceVolumeRange))
        }

        // Controls
        if let buttons = buttonFunctions {
            let options = EarbudButtonFunction.allCases.map { HeadsetChoiceOption(id: $0.rawValue, title: $0.title) }
            add(SonySettingID.leftButton, "Left Earbud", .controls, .choice(id: buttons.left.rawValue, options: options))
            add(SonySettingID.rightButton, "Right Earbud", .controls, .choice(id: buttons.right.rawValue, options: options))
        }
        if let cycle = ambientButtonCycle {
            add(SonySettingID.ambientButtonCycle, "Sound Mode Button", .controls,
                .choice(id: String(cycle.rawValue), options: choiceOptions(AmbientButtonCycle.self) { $0.title }))
        }
        if let touch = touchSensorEnabled {
            add(SonySettingID.touchSensor, "Touch Controls", .controls, .toggle(touch))
        }
        for setting in generalSettings where setting.isBoolean {
            if let value = setting.value {
                add(SonySettingID.general(slot: setting.slot), setting.title, .controls, .toggle(value))
            }
        }

        // Device
        if let autoPause = autoPause {
            add(SonySettingID.autoPause, "Pause When Taken Off", .device, .toggle(autoPause))
        }
        if let current = autoPowerOff {
            var ids = autoPowerOffOptions
            if !ids.contains(current) { ids.append(current) }
            add(SonySettingID.autoPowerOff, "Automatic Power Off", .device,
                .choice(id: String(current), options: ids.map {
                    HeadsetChoiceOption(id: String($0), title: AutoPowerOff.title(for: $0))
                }))
        }
        if let pairing = pairingMode {
            add(SonySettingID.pairingMode, "Pairing Mode", .device, .toggle(pairing))
        }
        return list
    }
}
