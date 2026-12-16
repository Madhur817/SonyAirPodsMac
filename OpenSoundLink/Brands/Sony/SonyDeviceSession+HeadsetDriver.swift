//
//  SonyDeviceSession+HeadsetDriver.swift
//  OpenSoundLink
//
//  The Sony session as a brand-neutral `HeadsetDriver`: thin forwarding to
//  the Sony setters, so every byte and timer stays the same. The app still
//  calls the Sony setters directly for the Sony pages; this is what the
//  brand-neutral parts (sound-mode pills, hotkey, URL scheme, scenes on
//  other brands' terms) and the generic extras go through.
//
//  Foundation-only.
//

import Foundation

extension SonyDeviceSession: HeadsetDriver {

    var brand: HeadsetBrand { .sony }

    /// MDR v2 first, then v1 (CLAUDE.md 4.1).
    var transportKind: HeadsetTransportKind {
        .rfcomm(serviceUUIDs: [SonyServiceUUID.mdrV2, SonyServiceUUID.mdrV1])
    }

    var snapshot: HeadsetSnapshot { status.headsetSnapshot(deviceName: deviceName) }

    /// The SDP service the channel opens on suggests the protocol version,
    /// used only if the headset never answers Init.
    func transportWillOpen(serviceUUID: String) {
        switch serviceUUID.uppercased() {
        case SonyServiceUUID.mdrV2: versionHint = .v2
        case SonyServiceUUID.mdrV1: versionHint = .v1
        default: break
        }
    }

    func setNoiseControl(_ selection: HeadsetNoiseSelection) {
        guard let mode = SoundMode(selection) else {
            trace("user: noise control \(selection.mode.rawValue) not on Sony headsets; ignored")
            return
        }
        setSoundMode(mode)
    }

    func sendMediaKey(_ control: HeadsetPlaybackControl) {
        sendPlaybackControl(PlaybackControl(control))
    }

    func setSoundStyle(id: String) {
        guard let mode = ListeningMode(rawValue: id) else { return }
        setListeningMode(mode)
    }

    /// Changes one of `status.sonyExtras` through its Sony setter. A value of
    /// the wrong kind, an unknown option or a setting the headset didn't
    /// report is ignored (the setters check the last).
    func set(settingID: String, value: HeadsetSettingValue) {
        func choice<T: RawRepresentable>(_ type: T.Type) -> T? where T.RawValue == UInt8 {
            guard case .choice(let id, _) = value, let raw = UInt8(id) else { return nil }
            return T(rawValue: raw)
        }
        var flag: Bool? { if case .toggle(let on) = value { return on } else { return nil } }
        var level: Int? { if case .level(let number, _) = value { return number } else { return nil } }
        func run<T>(_ argument: T?, _ action: (T) -> Void) {
            if let argument = argument { action(argument) }
        }

        switch settingID {
        case SonySettingID.ambientLevel:
            guard status.soundControl.supportedModes.contains(.ambientSound) else { return }
            run(level, setAmbientLevel)
        case SonySettingID.focusOnVoice:
            guard status.soundControl.supportedModes.contains(.ambientSound) else { return }
            run(flag, setFocusOnVoice)
        case SonySettingID.adaptiveAmbient:
            guard status.adaptiveAmbient != nil else { return }
            run(flag) { selectAmbientSound(adaptive: $0) }
        case SonySettingID.adaptiveSensitivity:
            run(choice(AdaptiveSensitivity.self), setAdaptiveSensitivity)
        case SonySettingID.backgroundMusicRoom:
            run(choice(BGMRoomSize.self), setBackgroundMusicRoom)
        case SonySettingID.dsee:
            guard status.supportsDSEE != false else { return }
            run(flag, setDSEE)
        case SonySettingID.connectionPriority:
            run(choice(ConnectionPriority.self), setConnectionPriority)
        case SonySettingID.ncOptimizer:
            guard case .action = value, let optimizer = status.ncOptimizer else { return }
            if optimizer.phase.isRunning { cancelNCOptimizer() } else { startNCOptimizer() }
        case SonySettingID.speakToChat:
            guard status.supportsSpeakToChat != false else { return }
            run(flag, setSpeakToChat)
        case SonySettingID.speakToChatSensitivity:
            guard var options = status.speakToChatOptions, let sensitivity = choice(ChatSensitivity.self) else { return }
            options.sensitivity = sensitivity
            setSpeakToChatOptions(options)
        case SonySettingID.speakToChatTimeout:
            guard var options = status.speakToChatOptions, let timeout = choice(ChatTimeout.self) else { return }
            options.timeout = timeout
            setSpeakToChatOptions(options)
        case SonySettingID.speakToChatVoiceFocus:
            guard var options = status.speakToChatOptions, options.voiceFocus != nil, let on = flag else { return }
            options.voiceFocus = on
            setSpeakToChatOptions(options)
        case SonySettingID.voiceGuidance:
            run(flag, setVoiceGuidance)
        case SonySettingID.voiceGuidanceVolume:
            run(level, setVoiceGuidanceVolume)
        case SonySettingID.leftButton, SonySettingID.rightButton:
            guard let buttons = status.buttonFunctions, case .choice(let id, _) = value,
                  let function = EarbudButtonFunction(rawValue: id) else { return }
            setButtonFunctions(settingID == SonySettingID.leftButton
                ? ButtonAssignment(left: function, right: buttons.right)
                : ButtonAssignment(left: buttons.left, right: function))
        case SonySettingID.ambientButtonCycle:
            run(choice(AmbientButtonCycle.self), setAmbientButtonCycle)
        case SonySettingID.touchSensor:
            run(flag, setTouchSensor)
        case SonySettingID.autoPause:
            run(flag, setAutoPause)
        case SonySettingID.autoPowerOff:
            guard case .choice(let id, _) = value, let raw = UInt8(id) else { return }
            setAutoPowerOff(raw)
        case SonySettingID.pairingMode:
            run(flag, setPairingMode)
        default:
            guard settingID.hasPrefix(SonySettingID.generalPrefix),
                  let slot = UInt8(settingID.dropFirst(SonySettingID.generalPrefix.count)),
                  let on = flag else { return }
            setGeneralSetting(slot: slot, value: on)
        }
    }
}
