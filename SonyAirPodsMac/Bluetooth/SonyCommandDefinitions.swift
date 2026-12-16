//
//  SonyCommandDefinitions.swift
//  SonyAirPodsMac
//
//  Sony MDR command payloads (v1 + v2) and a decoder for device replies.
//
//  Foundation-only on purpose: this file and SonyProtocolEngine.swift build as
//  a standalone Swift package (see Package.swift) so the protocol can be unit
//  tested with `swift test` on any machine, without Xcode or Bluetooth.
//
//  Byte layouts were cross-checked against two open-source implementations of
//  the protocol (Gadgetbridge's Sony support and Plutoberth/SonyHeadphonesClient).
//  Where those disagree with the original CLAUDE.md spec, the verified layout is
//  used; see the "Protocol corrections" section of README.md.
//

import Foundation

// MARK: - Protocol-level enums

/// MDR protocol generation. Detected from the length of the Init reply
/// (4-byte payload = v1, 8-byte payload = v2), with the SDP service UUID as a fallback hint.
enum SonyProtocolVersion: String, Equatable {
    case v1
    case v2
}

/// Frame "data type" byte (offset 1 of every frame).
enum MDRDataType: UInt8 {
    case data = 0x00
    case ack = 0x01
    /// All commands are sent with this type, both on v1 and v2 devices.
    case command1 = 0x0C
    /// Secondary command channel used by some v2 devices for notifications.
    case command2 = 0x0E
}

enum SonyServiceUUID {
    /// WH-1000XM3 and older; also exposed by many newer models.
    static let mdrV1 = "96CC203E-5068-46AD-B32D-E316F5E069BA"
    /// WH-1000XM4/XM5/XM6, WF-1000XM4/XM5, LinkBuds, WH-CH720N.
    static let mdrV2 = "956C7B26-D49A-4BA8-B03F-B17D393CB6E2"
}

/// The user-facing sound mode. Order matters: `next` drives the hotkey cycle
/// Noise Cancelling -> Ambient Sound -> Off -> Noise Cancelling.
enum SoundMode: String, CaseIterable, Identifiable, Equatable {
    case noiseCancelling
    case ambientSound
    case off

    var id: String { rawValue }

    var next: SoundMode {
        switch self {
        case .noiseCancelling: return .ambientSound
        case .ambientSound: return .off
        case .off: return .noiseCancelling
        }
    }

    /// Next mode in the hotkey cycle, skipping modes the headset lacks.
    func next(in supported: [SoundMode]) -> SoundMode? {
        guard !supported.isEmpty else { return nil }
        var candidate = next
        for _ in 0..<SoundMode.allCases.count {
            if supported.contains(candidate) { return candidate }
            candidate = candidate.next
        }
        return nil
    }

    var displayName: String {
        switch self {
        case .noiseCancelling: return "Noise Cancelling"
        case .ambientSound: return "Ambient Sound"
        case .off: return "Off"
        }
    }

    var shortName: String {
        switch self {
        case .noiseCancelling: return "Noise Cancel"
        case .ambientSound: return "Ambient"
        case .off: return "Off"
        }
    }

    /// SF Symbol name.
    var symbolName: String {
        switch self {
        case .noiseCancelling: return "person.wave.2.fill"
        case .ambientSound: return "ear.fill"
        case .off: return "circle.slash"
        }
    }
}

/// Which ambient-sound-control features a model has. Sony's budget models
/// skip noise cancelling (and some skip ambient sound too).
enum SoundControlSupport: Equatable {
    case noiseCancellingAndAmbient
    case ambientOnly
    case none

    var supportedModes: [SoundMode] {
        switch self {
        case .noiseCancellingAndAmbient: return [.noiseCancelling, .ambientSound, .off]
        case .ambientOnly: return [.ambientSound, .off]
        case .none: return []
        }
    }

    /// Models without noise cancelling, by name. Everything else is assumed
    /// to have both (all WH-1000XM*, WF-1000XM*, LinkBuds, WH-CH720N, WF-C700N).
    static func forModel(named name: String) -> SoundControlSupport {
        let upper = name.uppercased()
        if ["WF-C510"].contains(where: { upper.contains($0) }) { return .ambientOnly }
        if ["WF-C500", "WH-CH520"].contains(where: { upper.contains($0) }) { return .none }
        return .noiseCancellingAndAmbient
    }
}

/// Equalizer presets (identical codes on v1 and v2).
enum SonyEQPreset: UInt8, CaseIterable, Identifiable, Equatable {
    case off = 0x00
    case bright = 0x10
    case excited = 0x11
    case mellow = 0x12
    case relaxed = 0x13
    case vocal = 0x14
    case trebleBoost = 0x15
    case bassBoost = 0x16
    case speech = 0x17
    case manual = 0xA0
    case custom1 = 0xA1
    case custom2 = 0xA2

    var id: UInt8 { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .bright: return "Bright"
        case .excited: return "Excited"
        case .mellow: return "Mellow"
        case .relaxed: return "Relaxed"
        case .vocal: return "Vocal"
        case .trebleBoost: return "Treble Boost"
        case .bassBoost: return "Bass Boost"
        case .speech: return "Speech"
        case .manual: return "Manual"
        case .custom1: return "Custom 1"
        case .custom2: return "Custom 2"
        }
    }

    /// Presets that make sense to offer in a picker (custom slots need band editing).
    static let selectable: [SonyEQPreset] = [.off, .bright, .excited, .mellow, .relaxed,
                                             .vocal, .trebleBoost, .bassBoost, .speech]
}

enum SonyBatteryKind: Equatable {
    /// Over-ear headsets.
    case single
    /// Left + right earbud.
    case dual
    /// Left + right earbud, alternate request code some v2 earbuds use
    /// (`0x01` instead of `0x09`). Replies decode as `.dual`.
    case dualAlternate
    /// Charging case of true-wireless earbuds.
    case chargingCase
}

/// How a given device lays out the ambient-sound-control (ANC) payload.
/// Learned from the device's own replies; defaults are used until one arrives.
enum SonyANCLayout: Equatable {
    /// v1: `68 02 <on> <windFlag> <mode> 01 <voice> <level>` (8 bytes).
    case v1(windNoiseVariant: Bool)
    /// v2: `68 <15|17> 01 <on> <ambient> [<wind>] <voice> <level>` (7 or 8 bytes).
    case v2(subcode: UInt8, hasWindByte: Bool)
    /// v2 models without noise cancelling (e.g. WF-C510):
    /// `68 <22|21> 01 <on> <voice> <level | on>` (6 bytes).
    /// `0x22` ("ASM seamless") carries an ambient level; `0x21` is on/off only.
    case v2AmbientOnly(subcode: UInt8)

    static let ambientSeamlessSubcode: UInt8 = 0x22
    static let ambientOnOffSubcode: UInt8 = 0x21

    /// True for layouts that can't express noise cancelling.
    var isAmbientOnly: Bool {
        if case .v2AmbientOnly = self { return true }
        return false
    }

    static func defaultLayout(for version: SonyProtocolVersion,
                              soundControl: SoundControlSupport = .noiseCancellingAndAmbient) -> SonyANCLayout {
        switch version {
        case .v1: return .v1(windNoiseVariant: false)
        case .v2:
            return soundControl == .noiseCancellingAndAmbient
                ? .v2(subcode: 0x15, hasWindByte: false)
                : .v2AmbientOnly(subcode: ambientSeamlessSubcode)
        }
    }
}

// MARK: - Payload type codes

enum MDRPayload {
    static let initRequest: UInt8 = 0x00
    static let initReply: UInt8 = 0x01

    static let batteryRequestV1: UInt8 = 0x10
    static let batteryReplyV1: UInt8 = 0x11
    static let batteryNotifyV1: UInt8 = 0x13
    static let batteryRequestV2: UInt8 = 0x22
    static let batteryReplyV2: UInt8 = 0x23
    static let batteryNotifyV2: UInt8 = 0x25

    static let equalizerGet: UInt8 = 0x56
    static let equalizerReply: UInt8 = 0x57
    static let equalizerSet: UInt8 = 0x58
    static let equalizerNotify: UInt8 = 0x59

    static let ancGet: UInt8 = 0x66
    static let ancReply: UInt8 = 0x67
    static let ancSet: UInt8 = 0x68
    static let ancNotify: UInt8 = 0x69

    static let upscalingGet: UInt8 = 0xE6
    static let upscalingReply: UInt8 = 0xE7
    static let upscalingSet: UInt8 = 0xE8
    static let upscalingNotify: UInt8 = 0xE9

    static let systemGet: UInt8 = 0xF6
    static let systemReply: UInt8 = 0xF7
    static let systemSet: UInt8 = 0xF8
    static let systemNotify: UInt8 = 0xF9
}

// MARK: - Command builders

enum SonyCommand {
    static let ambientLevelRange: ClosedRange<Int> = 1...20

    /// Get Protocol Info. Must be the first command after the RFCOMM channel opens.
    static func initRequest() -> [UInt8] {
        [MDRPayload.initRequest, 0x00]
    }

    static func batteryRequest(_ kind: SonyBatteryKind, version: SonyProtocolVersion) -> [UInt8] {
        switch version {
        case .v1:
            let type: UInt8
            switch kind {
            case .single: type = 0x00
            case .dual, .dualAlternate: type = 0x01
            case .chargingCase: type = 0x02
            }
            return [MDRPayload.batteryRequestV1, type]
        case .v2:
            let type: UInt8
            switch kind {
            case .single: type = 0x00
            case .dual: type = 0x09
            case .dualAlternate: type = 0x01
            case .chargingCase: type = 0x0A
            }
            return [MDRPayload.batteryRequestV2, type]
        }
    }

    static func soundModeRequest(layout: SonyANCLayout) -> [UInt8] {
        switch layout {
        case .v1: return [MDRPayload.ancGet, 0x02]
        case .v2(let subcode, _): return [MDRPayload.ancGet, subcode]
        case .v2AmbientOnly(let subcode): return [MDRPayload.ancGet, subcode]
        }
    }

    /// Set Noise Cancelling / Ambient Sound / Off.
    static func setSoundMode(_ mode: SoundMode,
                             focusOnVoice: Bool,
                             ambientLevel: Int,
                             layout: SonyANCLayout) -> [UInt8] {
        let level = UInt8(clamping: min(max(ambientLevel, ambientLevelRange.lowerBound),
                                        ambientLevelRange.upperBound))
        let voice: UInt8 = (mode == .ambientSound && focusOnVoice) ? 0x01 : 0x00

        switch layout {
        case .v1(let windVariant):
            let enabled: UInt8 = mode == .off ? 0x00 : 0x11
            let modeByte: UInt8
            if windVariant {
                modeByte = mode == .noiseCancelling ? 0x02 : 0x00
            } else {
                modeByte = mode == .noiseCancelling ? 0x01 : 0x00
            }
            return [MDRPayload.ancSet, 0x02, enabled,
                    windVariant ? 0x02 : 0x00,
                    modeByte, 0x01, voice,
                    mode == .noiseCancelling ? 0x00 : level]

        case .v2(let subcode, let hasWindByte):
            var bytes: [UInt8] = [MDRPayload.ancSet, subcode, 0x01,
                                  mode == .off ? 0x00 : 0x01,
                                  mode == .ambientSound ? 0x01 : 0x00]
            if hasWindByte { bytes.append(0x02) }
            bytes.append(voice)
            bytes.append(level)
            return bytes

        case .v2AmbientOnly(let subcode):
            // Noise cancelling doesn't exist here; anything but ambient is off.
            let on: UInt8 = mode == .ambientSound ? 0x01 : 0x00
            let last = subcode == SonyANCLayout.ambientOnOffSubcode ? on : level
            return [MDRPayload.ancSet, subcode, 0x01, on, voice, last]
        }
    }

    /// DSEE / DSEE Extreme upscaling.
    static func setUpscaling(_ enabled: Bool, version: SonyProtocolVersion) -> [UInt8] {
        let flag: UInt8 = enabled ? 0x01 : 0x00
        switch version {
        case .v1: return [MDRPayload.upscalingSet, 0x02, 0x00, flag]
        case .v2: return [MDRPayload.upscalingSet, 0x01, flag]
        }
    }

    static func upscalingRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.upscalingGet, version == .v1 ? 0x02 : 0x01]
    }

    /// Speak-to-Chat on/off. Note the v2 flag is inverted (0x00 = enabled).
    static func setSpeakToChat(_ enabled: Bool, version: SonyProtocolVersion) -> [UInt8] {
        switch version {
        case .v1: return [MDRPayload.systemSet, 0x05, 0x01, enabled ? 0x01 : 0x00]
        case .v2: return [MDRPayload.systemSet, 0x0C, enabled ? 0x00 : 0x01, 0x01]
        }
    }

    static func speakToChatRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.systemGet, version == .v1 ? 0x05 : 0x0C]
    }

    static func setEqualizerPreset(_ preset: SonyEQPreset, version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.equalizerSet, version == .v1 ? 0x01 : 0x00, preset.rawValue, 0x00]
    }

    static func equalizerRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.equalizerGet, version == .v1 ? 0x01 : 0x00]
    }
}

// MARK: - Reply decoding

/// A decoded, semantically meaningful message from the headset.
enum SonyDeviceEvent: Equatable {
    case protocolInfo(SonyProtocolVersion)
    case battery(kind: SonyBatteryKind, level: Int, isCharging: Bool,
                 rightLevel: Int?, rightCharging: Bool?)
    case soundMode(SoundMode, focusOnVoice: Bool, ambientLevel: Int, layout: SonyANCLayout)
    case upscaling(Bool)
    case speakToChat(Bool)
    case equalizer(SonyEQPreset)
}

enum SonyPayloadDecoder {
    /// Decodes a command payload. `version` is nil until the Init reply is seen.
    /// Returns nil for payloads this app does not use.
    static func decode(_ p: [UInt8], version: SonyProtocolVersion?) -> SonyDeviceEvent? {
        guard let code = p.first else { return nil }

        if code == MDRPayload.initReply {
            switch p.count {
            case 4: return .protocolInfo(.v1)
            case 8: return .protocolInfo(.v2)
            default: return nil
            }
        }

        guard let version = version else { return nil }

        switch code {
        case MDRPayload.batteryReplyV1, MDRPayload.batteryNotifyV1,
             MDRPayload.batteryReplyV2, MDRPayload.batteryNotifyV2:
            return decodeBattery(p, version: version)
        case MDRPayload.ancReply, MDRPayload.ancNotify:
            return version == .v1 ? decodeANCv1(p) : decodeANCv2(p)
        case MDRPayload.upscalingReply, MDRPayload.upscalingNotify:
            if version == .v1, p.count == 4 { return .upscaling(p[3] != 0) }
            if version == .v2, p.count == 3, p[1] == 0x01 { return .upscaling(p[2] != 0) }
            return nil
        case MDRPayload.systemReply, MDRPayload.systemNotify:
            if version == .v1, p.count == 4, p[1] == 0x05, p[2] == 0x01 { return .speakToChat(p[3] != 0) }
            if version == .v2, p.count >= 3, p[1] == 0x0C { return .speakToChat(p[2] == 0x00) }
            return nil
        case MDRPayload.equalizerReply, MDRPayload.equalizerNotify:
            guard p.count >= 3, let preset = SonyEQPreset(rawValue: p[2]) else { return nil }
            return .equalizer(preset)
        default:
            return nil
        }
    }

    private static func decodeBattery(_ p: [UInt8], version: SonyProtocolVersion) -> SonyDeviceEvent? {
        guard p.count >= 4 else { return nil }
        let kind: SonyBatteryKind
        switch (version, p[1]) {
        case (_, 0x00): kind = .single
        case (.v1, 0x01), (.v2, 0x01), (.v2, 0x09): kind = .dual
        case (.v1, 0x02), (.v2, 0x0A): kind = .chargingCase
        default: return nil
        }
        let level = Int(min(p[2], 100))
        let charging = p[3] == 0x01
        if kind == .dual, p.count >= 6 {
            return .battery(kind: .dual, level: level, isCharging: charging,
                            rightLevel: Int(min(p[4], 100)), rightCharging: p[5] == 0x01)
        }
        return .battery(kind: kind, level: level, isCharging: charging, rightLevel: nil, rightCharging: nil)
    }

    /// v1: `67 02 <enabled> <windFlag> <mode> 01 <voice> <level>`
    private static func decodeANCv1(_ p: [UInt8]) -> SonyDeviceEvent? {
        guard p.count == 8, p[1] == 0x02 else { return nil }
        let windVariant = p[3] == 0x02
        let mode: SoundMode
        if p[2] == 0x00 {
            mode = .off
        } else if windVariant {
            // 0x02 = NC, 0x01 = wind-noise reduction (shown as NC), 0x00 = ambient
            mode = p[4] == 0x00 ? .ambientSound : .noiseCancelling
        } else {
            mode = p[4] == 0x01 ? .noiseCancelling : .ambientSound
        }
        return .soundMode(mode, focusOnVoice: p[6] != 0, ambientLevel: Int(p[7]),
                          layout: .v1(windNoiseVariant: windVariant))
    }

    /// v2: `67 <15|17> <x> <on> <ambient> [<wind>] <voice> <level>`
    private static func decodeANCv2(_ p: [UInt8]) -> SonyDeviceEvent? {
        if p.count == 6, p[1] == SonyANCLayout.ambientSeamlessSubcode || p[1] == SonyANCLayout.ambientOnOffSubcode {
            // [cmd, sub, valueChangeStatus, on, voice, level | onOff]
            let mode: SoundMode = p[3] != 0 ? .ambientSound : .off
            let level = p[1] == SonyANCLayout.ambientSeamlessSubcode ? Int(p[5]) : 0
            return .soundMode(mode, focusOnVoice: p[4] != 0, ambientLevel: level,
                              layout: .v2AmbientOnly(subcode: p[1]))
        }
        guard p.count == 7 || p.count == 8, p[1] == 0x15 || p[1] == 0x17 else { return nil }
        let hasWindByte = p[1] == 0x17 && p.count == 8
        let mode: SoundMode
        if p[3] == 0x00 {
            mode = .off
        } else {
            mode = p[4] == 0x01 ? .ambientSound : .noiseCancelling
        }
        let i = hasWindByte ? 6 : 5
        return .soundMode(mode, focusOnVoice: p[i] != 0, ambientLevel: Int(p[i + 1]),
                          layout: .v2(subcode: p[1], hasWindByte: hasWindByte))
    }
}
