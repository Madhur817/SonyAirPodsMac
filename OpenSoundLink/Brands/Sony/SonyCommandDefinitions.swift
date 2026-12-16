//
//  SonyCommandDefinitions.swift
//  OpenSoundLink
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
    /// v2 headsets with noise adaptation (WH-1000XM6 class, function 0x6D):
    /// `68 19 01 <on> <ambient> <voice> <level> <auto ambient> <sensitivity>`
    /// (9 bytes): the 0x17 layout plus automatic ambient sound and its
    /// sensitivity.
    case v2NoiseAdaptive

    static let ambientSeamlessSubcode: UInt8 = 0x22
    static let ambientOnOffSubcode: UInt8 = 0x21
    static let noiseAdaptiveSubcode: UInt8 = 0x19

    /// True for layouts that can't express noise cancelling.
    var isAmbientOnly: Bool {
        if case .v2AmbientOnly = self { return true }
        return false
    }

    static func defaultLayout(for version: SonyProtocolVersion,
                              soundControl: SoundControlSupport = .noiseCancellingAndAmbient,
                              noiseAdaptive: Bool = false) -> SonyANCLayout {
        switch version {
        case .v1: return .v1(windNoiseVariant: false)
        case .v2:
            if noiseAdaptive, soundControl == .noiseCancellingAndAmbient { return .v2NoiseAdaptive }
            return soundControl == .noiseCancellingAndAmbient
                ? .v2(subcode: 0x15, hasWindByte: false)
                : .v2AmbientOnly(subcode: ambientSeamlessSubcode)
        }
    }
}

// MARK: - Button controls

/// What a single earbud's button/touch panel does (WF-1000XM4/XM5, WF-C700N,
/// LinkBuds S, and probably WF-C510).
enum EarbudButtonFunction: String, CaseIterable, Identifiable, Equatable {
    case ambientSoundControl
    case playback
    case volume
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ambientSoundControl: return "Sound Mode"
        case .playback: return "Playback"
        case .volume: return "Volume"
        case .off: return "Off"
        }
    }

    /// Byte for this function. Ambient sound control is `0x00`, or `0x35`
    /// on models with wind-noise reduction; `ambientCode` is the one the
    /// headset itself reported.
    func code(ambientCode: UInt8) -> UInt8 {
        switch self {
        case .ambientSoundControl: return ambientCode
        case .playback: return 0x20
        case .volume: return 0x10
        case .off: return 0xFF
        }
    }

    init?(code: UInt8) {
        switch code {
        case 0x00, 0x35: self = .ambientSoundControl
        case 0x20: self = .playback
        case 0x10: self = .volume
        case 0xFF: self = .off
        default: return nil
        }
    }
}

struct ButtonAssignment: Equatable {
    var left: EarbudButtonFunction
    var right: EarbudButtonFunction
}

/// Which sound modes the headset's ambient-sound button steps through (v2).
enum AmbientButtonCycle: UInt8, CaseIterable, Identifiable, Equatable {
    case noiseCancellingAmbientOff = 0x01
    case noiseCancellingAmbient = 0x02
    case noiseCancellingOff = 0x03
    case ambientOff = 0x04

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .noiseCancellingAmbientOff: return "NC → Ambient → Off"
        case .noiseCancellingAmbient: return "NC ↔ Ambient"
        case .noiseCancellingOff: return "NC ↔ Off"
        case .ambientOff: return "Ambient ↔ Off"
        }
    }
}

// MARK: - Adaptive sound, optimizer, listening modes, playback

/// How readily automatic ambient sound reacts (v2 noise-adaptive layout).
enum AdaptiveSensitivity: UInt8, CaseIterable, Identifiable, Equatable {
    case standard = 0x00
    case high = 0x01
    case low = 0x02

    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .standard: return "Standard"
        case .high: return "High"
        case .low: return "Low"
        }
    }
}

/// Where the NC Optimizer is (v1 `OPT` status byte).
enum NCOptimizerPhase: UInt8, Equatable {
    case idle = 0x00
    case measuringWearing = 0x01
    case measuringPressure = 0x02
    case optimizing = 0x10
    case finished = 0x11

    var isRunning: Bool {
        switch self {
        case .measuringWearing, .measuringPressure, .optimizing: return true
        case .idle, .finished: return false
        }
    }

    var title: String {
        switch self {
        case .idle: return "Ready"
        case .measuringWearing: return "Checking how you wear them…"
        case .measuringPressure: return "Measuring air pressure…"
        case .optimizing: return "Optimizing…"
        case .finished: return "Done"
        }
    }
}

/// The NC Optimizer as the headset reports it. nil fields = not reported.
struct NCOptimizerState: Equatable {
    var phase: NCOptimizerPhase = .idle
    /// The fit has been measured at least once.
    var personalMeasured: Bool?
    /// Air pressure of the last optimization, in atm (0.7…1.0).
    var pressure: Double?
}

/// Sony's "Listening Mode": normal playback, Background Music (with a room
/// size) or Cinema. At most one of BGM and Cinema is on.
enum ListeningMode: String, CaseIterable, Identifiable, Equatable {
    case standard
    case backgroundMusic
    case cinema

    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "Standard"
        case .backgroundMusic: return "Background Music"
        case .cinema: return "Cinema"
        }
    }
}

/// Background Music's virtual room.
enum BGMRoomSize: UInt8, CaseIterable, Identifiable, Equatable {
    case small = 0x00
    case middle = 0x01
    case large = 0x02

    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .small: return "My Room"
        case .middle: return "Living Room"
        case .large: return "Café"
        }
    }
}

enum PlaybackState: UInt8, Equatable {
    case unknown = 0x00
    case playing = 0x01
    case paused = 0x02
    case stopped = 0x03
}

/// Media keys the headset can send to the playing device.
enum PlaybackControl: UInt8, Equatable {
    case pause = 0x01
    case nextTrack = 0x02
    case previousTrack = 0x03
    case play = 0x07
}

/// From the proximity sensors (v2, command table 2).
enum WearingStatus: UInt8, Equatable {
    case worn = 0x00
    case unknown = 0x01
    case leftRemoved = 0x02
    case rightRemoved = 0x03
    case removed = 0x04

    func title(for form: DeviceForm) -> String {
        switch self {
        case .worn: return form == .earbuds ? "In Both Ears" : "On Head"
        case .unknown: return "Unknown"
        case .leftRemoved: return "Left Earbud Out"
        case .rightRemoved: return "Right Earbud Out"
        case .removed: return form == .earbuds ? "Not in Ears" : "Not Worn"
        }
    }
}

/// The headset's estimate of how loud listening is (Safe Listening).
struct SoundPressureReading: Equatable {
    /// dB, nil while the headset can't measure.
    var level: Int?
    /// Why there is no level: `00` not playing, `01` in a call, `02` not worn.
    var reasonCode: UInt8

    var unavailableReason: String {
        switch reasonCode {
        case 0x01: return "In a call"
        case 0x02: return "Not worn"
        default: return "Not playing"
        }
    }
}

// MARK: - Multipoint (paired source devices)

/// A phone, computer or tablet the headset is paired with.
struct PairedDevice: Equatable, Identifiable {
    /// "AA:BB:CC:DD:EE:FF", as the headset reports it.
    var address: String
    var name: String
    var isConnected: Bool
    /// The device audio is currently coming from.
    var isPlaying: Bool

    var id: String { address }

    /// Compares Bluetooth addresses written as `aa-bb-…` or `AA:BB:…`.
    static func normalizedAddress(_ address: String) -> String {
        address.uppercased().replacingOccurrences(of: "-", with: ":")
    }
}

/// The two forms of Sony's paired-device list (T2 "peripheral" commands).
enum PairedDeviceListKind: UInt8, Equatable {
    /// `PAIRING_DEVICE_MANAGEMENT_CLASSIC_BT` (v2).
    case classic = 0x00
    /// The same list on v1 headsets (WH-1000XM3/XM4). List only: v1 has no
    /// connect / switch commands here.
    case classicV1 = 0x01
    /// `PAIRING_DEVICE_MANAGEMENT_WITH_BLUETOOTH_CLASS_OF_DEVICE`: each
    /// entry also carries a 3-byte Class of Device.
    case withClassOfDevice = 0x02
}

enum PeripheralAction: UInt8, Equatable {
    case disconnect = 0x00
    case connect = 0x01
    case unpair = 0x02
}

// MARK: - Device capabilities and settings (from the headset's own reports)

/// Sony "support function" codes this app uses to decide what to ask for.
/// The headset lists the functions it has in its reply to `06 00`.
enum SonyFunction {
    enum V1 {
        static let battery: UInt8 = 0x11, leftRightBattery: UInt8 = 0x15, caseBattery: UInt8 = 0x18
        static let codecIndicator: UInt8 = 0x13
        static let powerOff: UInt8 = 0x21
        static let pairingManagement: UInt8 = 0x38
        static let voiceGuidance: UInt8 = 0x39
        static let presetEQ: UInt8 = 0x51, presetEQFixed: UInt8 = 0x53
        static let noiseCancellingOnly: UInt8 = 0x61, noiseAndAmbient: UInt8 = 0x62, ambientOnly: UInt8 = 0x63
        static let generalSettings: [UInt8] = [0xD1, 0xD2, 0xD3]
        static let connectionMode: UInt8 = 0xE1
        static let upscaling: UInt8 = 0xE2
        static let controlByWearing: UInt8 = 0xF3
        static let autoPowerOff: UInt8 = 0xF4
        static let speakToChat: UInt8 = 0xF5
        static let assignable: UInt8 = 0xF6
        static let ncOptimizer: UInt8 = 0x81
        static let playbackController: UInt8 = 0xA1
    }
    enum V2 {
        static let codecIndicator: UInt8 = 0x12
        static let battery: UInt8 = 0x20, leftRightBattery: UInt8 = 0x21, caseBattery: UInt8 = 0x22
        static let batteryThreshold: UInt8 = 0x28, leftRightBatteryThreshold: UInt8 = 0x29
        static let caseBatteryThreshold: UInt8 = 0x2A
        static let powerOff: UInt8 = 0x23, autoPowerOff: UInt8 = 0x24, autoPowerOffWearing: UInt8 = 0x25
        static let presetEQ: [(function: UInt8, type: UInt8)] = [(0x50, 0x00), (0x52, 0x02), (0x53, 0x03), (0x57, 0x04)]
        /// Any of these means the headset has some sound-mode control.
        static let soundControl: ClosedRange<UInt8> = 0x60...0x6F
        static let ambientLevelOnly: UInt8 = 0x67
        static let ncAndAmbient: [UInt8] = [0x68, 0x6A, 0x6B, 0x6C, 0x6D]
        static let generalSettings: [UInt8] = [0xD1, 0xD2, 0xD3, 0xD4]
        static let connectionMode: UInt8 = 0xE1
        static let upscaling: UInt8 = 0xE2
        static let autoPause: UInt8 = 0xF1
        static let assignable: UInt8 = 0xF3
        static let speakToChat: UInt8 = 0xFC
        /// NC with dual mode switch (ANC sub-command 0x17).
        static let ncDualAmbientLevel: UInt8 = 0x6B
        /// The same plus noise adaptation (ANC sub-command 0x19).
        static let ncAmbientNoiseAdaptation: UInt8 = 0x6D
        static let playbackController: ClosedRange<UInt8> = 0xA1...0xA4
        static let listeningOption: UInt8 = 0xE6
        static let backgroundMusic: UInt8 = 0xE4, backgroundMusicWithErrorCode: UInt8 = 0xEB
        static let upmixCinema: UInt8 = 0xE5
        static let wearingStatusDetector: UInt8 = 0xF6
        // Command table 2
        static let pairingClassic: UInt8 = 0x30, sourceSwitch: UInt8 = 0x31
        static let pairingWithClassOfDevice: [UInt8] = [0x32, 0x33]
        static let voiceGuidance: [UInt8] = Array(0x40...0x45)
        static let voiceGuidanceVolume: [UInt8] = [0x42, 0x43]
        /// Safe Listening HBS 1, HBS 2, TWS 1, TWS 2, in the order Sony's app
        /// prefers them. The inquired type is the code minus 0x50.
        static let safeListening: [UInt8] = [0x50, 0x52, 0x51, 0x53]
        static let wearingStatusChecker: UInt8 = 0xF0
    }
}

enum AudioCodec: UInt8, Equatable {
    case unsettled = 0x00, sbc = 0x01, aac = 0x02, ldac = 0x10, aptX = 0x20, aptXHD = 0x21, lc3 = 0x30

    var title: String {
        switch self {
        case .unsettled: return "—"
        case .sbc: return "SBC"
        case .aac: return "AAC"
        case .ldac: return "LDAC"
        case .aptX: return "aptX"
        case .aptXHD: return "aptX HD"
        case .lc3: return "LC3"
        }
    }
}

struct EqualizerPresetInfo: Equatable, Identifiable {
    var id: UInt8
    var name: String

    /// Sony's names for preset codes, for headsets that send empty names.
    static func displayName(for id: UInt8) -> String {
        if let known = SonyEQPreset(rawValue: id) { return known.displayName }
        switch id {
        case 0x01: return "Rock"
        case 0x02: return "Pop"
        case 0x03: return "Jazz"
        case 0x04: return "Dance"
        case 0x05: return "EDM"
        case 0x06: return "R&B/Hip-Hop"
        case 0x07: return "Acoustic"
        case 0x20: return "Gaming"
        case 0xA3: return "Custom 3"
        default: return String(format: "Preset %02X", id)
        }
    }
}

/// What the headset's equalizer offers, from its `51` capability reply.
struct EqualizerCapability: Equatable {
    var inquiredType: UInt8
    var presets: [EqualizerPresetInfo]
    /// Adjustable bands, not counting Clear Bass.
    var bandCount: Int
    var hasClearBass: Bool
    /// Raw step value that means 0 dB.
    var stepCenter: Int

    var bandRange: ClosedRange<Int> { -stepCenter...stepCenter }

    /// Band labels: Sony's 5-band EQ is 400 Hz…16 kHz; 10-band is 31 Hz…16 kHz.
    var bandLabels: [String] {
        switch bandCount {
        case 5: return ["400", "1k", "2.5k", "6.3k", "16k"]
        case 10: return ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
        default: return (1...max(bandCount, 1)).map { "\($0)" }
        }
    }
}

enum ConnectionPriority: UInt8, CaseIterable, Identifiable, Equatable {
    case soundQuality = 0x00
    case stableConnection = 0x01

    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .soundQuality: return "Prioritize Sound Quality"
        case .stableConnection: return "Prioritize Stable Connection"
        }
    }
}

enum ChatSensitivity: UInt8, CaseIterable, Identifiable, Equatable {
    case auto = 0x00, high = 0x01, low = 0x02
    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .high: return "High"
        case .low: return "Low"
        }
    }
}

enum ChatTimeout: UInt8, CaseIterable, Identifiable, Equatable {
    case short = 0x00, standard = 0x01, long = 0x02, never = 0x03
    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .short: return "Short (about 15 s)"
        case .standard: return "Standard (about 30 s)"
        case .long: return "Long (about 1 min)"
        case .never: return "Don't end automatically"
        }
    }
}

struct SpeakToChatOptions: Equatable {
    var sensitivity: ChatSensitivity
    var timeout: ChatTimeout
    /// v1 only (WH-1000XM4). nil on v2.
    var voiceFocus: Bool?
}

enum AutoPowerOff {
    static func title(for id: UInt8) -> String {
        switch id {
        case 0x00: return "After 5 minutes"
        case 0x04: return "After 15 minutes"
        case 0x01: return "After 30 minutes"
        case 0x02: return "After 1 hour"
        case 0x03: return "After 3 hours"
        case 0x10: return "When taken off"
        case 0x11: return "Don't turn off"
        default: return String(format: "Option %02X", id)
        }
    }

    static let v2Options: [UInt8] = [0x00, 0x04, 0x01, 0x02, 0x03, 0x11]
    static let v2WearingOptions: [UInt8] = [0x10, 0x00, 0x04, 0x01, 0x02, 0x03, 0x11]
}

/// A switch the headset describes itself (`D1` reply), e.g. multipoint or
/// the touch panel. Sony sends an internal key; titles map the known ones.
struct GeneralSetting: Equatable, Identifiable {
    var slot: UInt8
    var key: String
    var isBoolean: Bool
    var value: Bool?

    var id: UInt8 { slot }

    var title: String {
        switch key {
        case "TOUCH_PANEL_SETTING": return "Touch Sensor Control Panel"
        case "MULTIPOINT_SETTING": return "Connect to 2 Devices Simultaneously"
        case "SIDETONE_SETTING": return "Capture Voice During a Phone Call"
        case "ASSIGNABLE_KEY_SETTING": return "Custom Button"
        case "": return String(format: "Setting %02X", slot)
        default: return key.split(separator: "_").map { $0.capitalized }.joined(separator: " ")
        }
    }

    /// Consequences the user should know before changing it.
    var detail: String? {
        key.contains("MULTIPOINT") ? "Changing this reconnects the headphones." : nil
    }

    var symbolName: String {
        switch key {
        case "TOUCH_PANEL_SETTING": return "hand.tap"
        case "MULTIPOINT_SETTING": return "laptopcomputer.and.iphone"
        case "SIDETONE_SETTING": return "phone"
        default: return "switch.2"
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

    /// v1 touch sensor (`D2` sub-command).
    static let generalSettingGet: UInt8 = 0xD6
    static let generalSettingReply: UInt8 = 0xD7
    static let generalSettingSet: UInt8 = 0xD8
    static let generalSettingNotify: UInt8 = 0xD9

    /// v2 ambient-sound button cycle. (On v1 these codes are Speak-to-Chat
    /// settings, so decode them only on v2.)
    static let ambientButtonGet: UInt8 = 0xFA
    static let ambientButtonReply: UInt8 = 0xFB
    static let ambientButtonSet: UInt8 = 0xFC
    static let ambientButtonNotify: UInt8 = 0xFD

    /// NC Optimizer (v1 `OPT_*`, inquired type `01`).
    static let optimizerGetStatus: UInt8 = 0x82
    static let optimizerRetStatus: UInt8 = 0x83
    static let optimizerSetStatus: UInt8 = 0x84
    static let optimizerNotifyStatus: UInt8 = 0x85
    static let optimizerGetParam: UInt8 = 0x86
    static let optimizerRetParam: UInt8 = 0x87
    static let optimizerNotifyParam: UInt8 = 0x89

    /// Playback controller (`PLAY_*`): status and media keys, volume.
    static let playGetStatus: UInt8 = 0xA2
    static let playRetStatus: UInt8 = 0xA3
    static let playSetStatus: UInt8 = 0xA4
    static let playNotifyStatus: UInt8 = 0xA5
    static let playGetParam: UInt8 = 0xA6
    static let playRetParam: UInt8 = 0xA7
    static let playSetParam: UInt8 = 0xA8
    static let playNotifyParam: UInt8 = 0xA9
    /// Inquired type of the playback controller; volume data type on v1.
    static let playbackControllerType: UInt8 = 0x01
    static let musicVolumeType: UInt8 = 0x20

    /// v2 audio status (`AUDIO_*_STATUS`): whether a listening mode can be
    /// switched on right now. (`E6`…`E9` are the `upscaling*` codes above.)
    static let audioGetStatus: UInt8 = 0xE2
    static let audioRetStatus: UInt8 = 0xE3
    static let audioNotifyStatus: UInt8 = 0xE5
    /// v2 audio inquired types of the listening modes.
    static let backgroundMusicType: UInt8 = 0x03
    static let cinemaType: UInt8 = 0x04
    static let backgroundMusicWithErrorCodeType: UInt8 = 0x09

    // Command table 2 (frame type 0x0E): safe listening, wearing status.
    static let safeListeningGetExtendedParam: UInt8 = 0x5A
    static let safeListeningRetExtendedParam: UInt8 = 0x5B
    static let systemGetStatusT2: UInt8 = 0xF2
    static let systemRetStatusT2: UInt8 = 0xF3
    static let systemNotifyStatusT2: UInt8 = 0xF5
    static let wearingStatusType: UInt8 = 0x00

    // Command table 2 (frame type 0x0E): paired-device management.
    static let peripheralGetParam: UInt8 = 0x36
    static let peripheralReplyParam: UInt8 = 0x37
    static let peripheralNotifyParam: UInt8 = 0x39
    static let peripheralSetExtendedParam: UInt8 = 0x3C
    static let peripheralNotifyExtendedParam: UInt8 = 0x3D
    /// Inquired type of the "play audio from this device" command.
    static let peripheralSourceSwitch: UInt8 = 0x01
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
        case .v2NoiseAdaptive: return [MDRPayload.ancGet, SonyANCLayout.noiseAdaptiveSubcode]
        }
    }

    /// Set Noise Cancelling / Ambient Sound / Off. `adaptive` and
    /// `adaptiveSensitivity` are used only by the noise-adaptive layout.
    static func setSoundMode(_ mode: SoundMode,
                             focusOnVoice: Bool,
                             ambientLevel: Int,
                             layout: SonyANCLayout,
                             adaptive: Bool = false,
                             adaptiveSensitivity: AdaptiveSensitivity = .standard) -> [UInt8] {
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

        case .v2NoiseAdaptive:
            // [cmd, 19, valueChangeStatus, totalEffect, NC 00 / ASM 01,
            //  voice, level, autoAmbient off 00 / on 01, sensitivity]
            return [MDRPayload.ancSet, SonyANCLayout.noiseAdaptiveSubcode, 0x01,
                    mode == .off ? 0x00 : 0x01,
                    mode == .ambientSound ? 0x01 : 0x00,
                    voice, level,
                    adaptive ? 0x01 : 0x00,
                    adaptiveSensitivity.rawValue]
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

    // MARK: Button controls

    static func buttonFunctionsRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.systemGet, version == .v1 ? 0x06 : 0x03]
    }

    static func setButtonFunctions(_ assignment: ButtonAssignment, ambientCode: UInt8,
                                   version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.systemSet, version == .v1 ? 0x06 : 0x03, 0x02,
         assignment.left.code(ambientCode: ambientCode),
         assignment.right.code(ambientCode: ambientCode)]
    }

    /// v2 only.
    static func ambientButtonCycleRequest() -> [UInt8] {
        [MDRPayload.ambientButtonGet, 0x03]
    }

    /// v2 only. `variant` is `0x00` or `0x35` depending on the model; use the
    /// one the headset reported.
    static func setAmbientButtonCycle(_ cycle: AmbientButtonCycle, variant: UInt8) -> [UInt8] {
        [MDRPayload.ambientButtonSet, 0x03, 0x01, variant, 0x01, 0x00, cycle.rawValue]
    }

    /// v1 only (e.g. WH-1000XM3/XM4 touch panel).
    static func touchSensorRequest() -> [UInt8] {
        [MDRPayload.generalSettingGet, 0xD2]
    }

    static func setTouchSensor(_ enabled: Bool) -> [UInt8] {
        [MDRPayload.generalSettingSet, 0xD2, 0x01, enabled ? 0x01 : 0x00]
    }

    // MARK: Capability discovery

    static func supportFunctionsRequest() -> [UInt8] { [0x06, 0x00] }

    /// `01` model name, `02` firmware version.
    static func deviceInfoRequest(_ type: UInt8) -> [UInt8] { [0x04, type] }

    static func codecRequest(version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [0x18, 0x00] : [0x12, 0x02]
    }

    /// Battery query by raw type (v2 also has `02` case, `08` single).
    static func batteryRequest(type: UInt8, version: SonyProtocolVersion) -> [UInt8] {
        [version == .v1 ? MDRPayload.batteryRequestV1 : MDRPayload.batteryRequestV2, type]
    }

    // MARK: Equalizer (capability, bands)

    static func defaultEqualizerType(version: SonyProtocolVersion) -> UInt8 { version == .v1 ? 0x01 : 0x00 }

    static func equalizerCapabilityRequest(type: UInt8) -> [UInt8] { [0x50, type, 0x01] }

    static func equalizerRequest(type: UInt8) -> [UInt8] { [MDRPayload.equalizerGet, type] }

    static func setEqualizerPreset(id: UInt8, type: UInt8) -> [UInt8] {
        [MDRPayload.equalizerSet, type, id, 0x00]
    }

    /// Band levels in dB steps (−center…center), plus Clear Bass when the
    /// headset has it. v1 applies them to the editable preset (`FF`).
    static func setEqualizerBands(_ bands: [Int], clearBass: Int?, capability: EqualizerCapability,
                                  presetID: UInt8, version: SonyProtocolVersion) -> [UInt8] {
        let center = capability.stepCenter
        func step(_ value: Int) -> UInt8 {
            UInt8(clamping: min(max(value, -center), center) + center)
        }
        var steps: [UInt8] = []
        if capability.hasClearBass { steps.append(step(clearBass ?? 0)) }
        steps += bands.map(step)
        let preset: UInt8 = version == .v1 ? 0xFF : presetID
        return [MDRPayload.equalizerSet, capability.inquiredType, preset, UInt8(steps.count)] + steps
    }

    // MARK: Sound quality

    static func connectionPriorityRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.upscalingGet, version == .v1 ? 0x01 : 0x00]
    }

    static func setConnectionPriority(_ value: ConnectionPriority, version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [MDRPayload.upscalingSet, 0x01, 0x00, value.rawValue]
                       : [MDRPayload.upscalingSet, 0x00, value.rawValue]
    }

    static func speakToChatOptionsRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.ambientButtonGet, version == .v1 ? 0x05 : 0x0C]
    }

    static func setSpeakToChatOptions(_ options: SpeakToChatOptions, version: SonyProtocolVersion) -> [UInt8] {
        switch version {
        case .v1:
            return [MDRPayload.ambientButtonSet, 0x05, 0x00, options.sensitivity.rawValue,
                    options.voiceFocus == true ? 0x01 : 0x00, options.timeout.rawValue]
        case .v2:
            return [MDRPayload.ambientButtonSet, 0x0C, options.sensitivity.rawValue, options.timeout.rawValue]
        }
    }

    // MARK: Power and wearing

    /// v1 also needs the option list: `F0 04`. v2 `wearingVariant` models
    /// (auto power off when taken off) use type `05`.
    static func autoPowerOffRequest(version: SonyProtocolVersion, wearingVariant: Bool = false) -> [UInt8] {
        version == .v1 ? [MDRPayload.systemGet, 0x04] : [0x26, wearingVariant ? 0x05 : 0x04]
    }

    static func autoPowerOffOptionsRequest() -> [UInt8] { [0xF0, 0x04] }

    static func setAutoPowerOff(_ id: UInt8, version: SonyProtocolVersion, wearingVariant: Bool = false) -> [UInt8] {
        version == .v1 ? [MDRPayload.systemSet, 0x04, 0x01, id, id] : [0x28, wearingVariant ? 0x05 : 0x04, id, 0x00]
    }

    /// "Pause when taken off".
    static func autoPauseRequest(version: SonyProtocolVersion) -> [UInt8] {
        [MDRPayload.systemGet, version == .v1 ? 0x03 : 0x01]
    }

    static func setAutoPause(_ enabled: Bool, version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [MDRPayload.systemSet, 0x03, 0x00, enabled ? 0x01 : 0x00]
                       : [MDRPayload.systemSet, 0x01, enabled ? 0x00 : 0x01]
    }

    /// Turns the headset off. No reply.
    static func powerOff(version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [0x22, 0x00, 0x01] : [0x24, 0x03, 0x01]
    }

    // MARK: General settings (headset-described switches)

    static func generalSettingInfoRequest(slot: UInt8) -> [UInt8] { [0xD0, slot, 0x01] }

    static func generalSettingRequest(slot: UInt8) -> [UInt8] { [MDRPayload.generalSettingGet, slot] }

    static func setGeneralSetting(slot: UInt8, value: Bool, version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [MDRPayload.generalSettingSet, slot, 0x01, value ? 0x01 : 0x00]
                       : [MDRPayload.generalSettingSet, slot, 0x00, value ? 0x00 : 0x01]
    }

    // MARK: Command table 2: voice guidance, pairing mode

    static func voiceGuidanceRequest(version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [0x46, 0x01, 0x01] : [0x46, 0x01]
    }

    static func setVoiceGuidance(_ enabled: Bool, version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [0x48, 0x01, 0x01, enabled ? 0x01 : 0x00] : [0x48, 0x01, enabled ? 0x00 : 0x01]
    }

    static let voiceGuidanceVolumeRange = -2...2

    static func voiceGuidanceVolumeRequest() -> [UInt8] { [0x46, 0x20] }

    static func setVoiceGuidanceVolume(_ value: Int) -> [UInt8] {
        let clamped = Int8(min(max(value, voiceGuidanceVolumeRange.lowerBound), voiceGuidanceVolumeRange.upperBound))
        return [0x48, 0x20, UInt8(bitPattern: clamped), 0x00]
    }

    /// Pairing mode lets a new phone or computer pair with the headset.
    static func pairingModeRequest(kind: PairedDeviceListKind) -> [UInt8] { [0x32, kind.rawValue] }

    static func setPairingMode(_ enabled: Bool, kind: PairedDeviceListKind) -> [UInt8] {
        [0x34, kind.rawValue, enabled ? 0x01 : 0x00, 0x00]
    }

    // MARK: NC Optimizer (v1)

    static func ncOptimizerStatusRequest() -> [UInt8] { [MDRPayload.optimizerGetStatus, 0x01] }

    /// Personal fit and air pressure of the last optimization.
    static func ncOptimizerResultRequest() -> [UInt8] { [MDRPayload.optimizerGetParam, 0x01] }

    /// `84 01 00 <01 start | 00 cancel>`.
    static func setNCOptimizer(start: Bool) -> [UInt8] {
        [MDRPayload.optimizerSetStatus, 0x01, 0x00, start ? 0x01 : 0x00]
    }

    // MARK: Playback controller

    static let playbackVolumeRange: ClosedRange<Int> = 0...30

    static func playbackStatusRequest() -> [UInt8] {
        [MDRPayload.playGetStatus, MDRPayload.playbackControllerType]
    }

    /// Sends a media key to the device that is playing: `A4 01 00 <key>`.
    static func playbackControl(_ control: PlaybackControl) -> [UInt8] {
        [MDRPayload.playSetStatus, MDRPayload.playbackControllerType, 0x00, control.rawValue]
    }

    /// v1 `A6 01 20`, v2 `A6 20`.
    static func volumeRequest(version: SonyProtocolVersion) -> [UInt8] {
        version == .v1 ? [MDRPayload.playGetParam, MDRPayload.playbackControllerType, MDRPayload.musicVolumeType]
                       : [MDRPayload.playGetParam, MDRPayload.musicVolumeType]
    }

    static func setVolume(_ volume: Int, version: SonyProtocolVersion) -> [UInt8] {
        let value = UInt8(clamping: min(max(volume, playbackVolumeRange.lowerBound), playbackVolumeRange.upperBound))
        return version == .v1
            ? [MDRPayload.playSetParam, MDRPayload.playbackControllerType, MDRPayload.musicVolumeType, value]
            : [MDRPayload.playSetParam, MDRPayload.musicVolumeType, value]
    }

    // MARK: Listening mode (v2)

    /// `type` is `03` / `09` (Background Music) or `04` (Cinema).
    static func listeningModeRequest(type: UInt8) -> [UInt8] { [MDRPayload.upscalingGet, type] }

    /// Whether the mode can be switched on now.
    static func listeningModeStatusRequest(type: UInt8) -> [UInt8] { [MDRPayload.audioGetStatus, type] }

    /// `E8 <03|09> <00 on | 01 off> <room>`.
    static func setBackgroundMusic(_ enabled: Bool, room: BGMRoomSize, type: UInt8) -> [UInt8] {
        [MDRPayload.upscalingSet, type, enabled ? 0x00 : 0x01, room.rawValue]
    }

    /// `E8 04 <00 on | 01 off>`.
    static func setCinema(_ enabled: Bool) -> [UInt8] {
        [MDRPayload.upscalingSet, MDRPayload.cinemaType, enabled ? 0x00 : 0x01]
    }

    // MARK: Safe listening, wearing status (v2, frame type 0x0E)

    /// `type` 00 HBS 1, 01 TWS 1, 02 HBS 2, 03 TWS 2.
    static func soundPressureRequest(type: UInt8) -> [UInt8] {
        [MDRPayload.safeListeningGetExtendedParam, type]
    }

    static func wearingStatusRequest() -> [UInt8] {
        [MDRPayload.systemGetStatusT2, MDRPayload.wearingStatusType]
    }

    // MARK: Multipoint (send with frame type 0x0E)

    static func pairedDevicesRequest(_ kind: PairedDeviceListKind) -> [UInt8] {
        [MDRPayload.peripheralGetParam, kind.rawValue]
    }

    static func peripheralAction(_ action: PeripheralAction, address: String,
                                 kind: PairedDeviceListKind) -> [UInt8]? {
        guard let mac = addressBytes(address) else { return nil }
        return [MDRPayload.peripheralSetExtendedParam, kind.rawValue, action.rawValue] + mac
    }

    /// Makes `address` the device audio plays from.
    static func switchPlaybackSource(to address: String) -> [UInt8]? {
        guard let mac = addressBytes(address) else { return nil }
        return [MDRPayload.peripheralSetExtendedParam, MDRPayload.peripheralSourceSwitch] + mac
    }

    /// The headset wants the 17-character ASCII form "AA:BB:CC:DD:EE:FF".
    private static func addressBytes(_ address: String) -> [UInt8]? {
        let bytes = Array(PairedDevice.normalizedAddress(address).utf8)
        return bytes.count == 17 ? bytes : nil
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
    /// `ambientCode` is the byte the headset uses for "sound mode" (0x00/0x35),
    /// nil if neither side is set to it.
    case buttonFunctions(ButtonAssignment, ambientCode: UInt8?)
    case ambientButtonCycle(AmbientButtonCycle, variant: UInt8)
    case touchSensor(Bool)
    case pairedDevices([PairedDevice], kind: PairedDeviceListKind)
    case peripheralResult(PeripheralOutcome)

    case supportFunctions([UInt8], table: Int)
    /// `01` model name, `02` firmware.
    case deviceInfo(type: UInt8, value: String)
    case codec(AudioCodec?)
    case equalizerCapability(EqualizerCapability)
    /// Preset plus raw band steps (empty if the headset sent none).
    case equalizerLevels(presetID: UInt8, steps: [UInt8])
    case connectionPriority(ConnectionPriority)
    case speakToChatOptions(SpeakToChatOptions)
    case autoPowerOff(UInt8)
    case autoPowerOffOptions([UInt8])
    case autoPause(Bool)
    case generalSettingInfo(GeneralSetting)
    case generalSettingValue(slot: UInt8, value: Bool)
    case voiceGuidance(Bool)
    case voiceGuidanceVolume(Int)
    case pairingMode(Bool)

    /// ANC state in the noise-adaptive layout (sub-command 0x19).
    case noiseAdaptiveSoundMode(SoundMode, focusOnVoice: Bool, ambientLevel: Int,
                                adaptive: Bool, sensitivity: AdaptiveSensitivity)
    case ncOptimizerPhase(NCOptimizerPhase)
    case ncOptimizerResult(personalMeasured: Bool?, pressure: Double?)
    case playbackState(PlaybackState)
    case volume(Int)
    /// A listening mode's switch (`type` 03 / 09 BGM with its room, 04 Cinema).
    case listeningModeSetting(type: UInt8, enabled: Bool, room: BGMRoomSize?)
    /// Whether that mode can be switched on now.
    case listeningModeAvailability(type: UInt8, available: Bool)
    case soundPressure(SoundPressureReading)
    case wearingStatus(WearingStatus)
}

/// How a connect / disconnect / forget / switch-source request ended.
enum PeripheralOutcome: Equatable {
    case succeeded(address: String)
    case inProgress
    case failed(String)
}

enum SonyPayloadDecoder {
    /// Decodes a command payload. `version` is nil until the Init reply is seen.
    /// `dataType` is the frame type: command table 1 (0x0C) and table 2 (0x0E)
    /// reuse the same codes for different things.
    /// Returns nil for payloads this app does not use.
    static func decode(_ p: [UInt8], version: SonyProtocolVersion?,
                       dataType: UInt8 = MDRDataType.command1.rawValue) -> SonyDeviceEvent? {
        guard let code = p.first else { return nil }

        if dataType == MDRDataType.command2.rawValue {
            guard let version = version else { return nil }
            return decodeTable2(p, version: version)
        }

        if code == MDRPayload.initReply {
            switch p.count {
            case 4: return .protocolInfo(.v1)
            case 8: return .protocolInfo(.v2)
            default: return nil
            }
        }

        guard let version = version else { return nil }

        if let event = decodeDiscovery(p, version: version) { return event }
        if let event = decodeSettings(p, version: version) { return event }

        switch code {
        case MDRPayload.batteryReplyV1, MDRPayload.batteryNotifyV1,
             MDRPayload.batteryReplyV2, MDRPayload.batteryNotifyV2:
            return decodeBattery(p, version: version)
        case MDRPayload.ancReply, MDRPayload.ancNotify:
            return version == .v1 ? decodeANCv1(p) : decodeANCv2(p)
        case MDRPayload.upscalingReply, MDRPayload.upscalingNotify:
            // v1 [E7, 01 priority | 02 DSEE, x, value]; v2 [E7, 00 priority | 01 DSEE, value]
            if version == .v1, p.count == 4, p[1] == 0x02 { return .upscaling(p[3] != 0) }
            if version == .v1, p.count == 4, p[1] == 0x01 { return ConnectionPriority(rawValue: p[3]).map { .connectionPriority($0) } }
            if version == .v2, p.count == 3, p[1] == 0x01 { return .upscaling(p[2] != 0) }
            if version == .v2, p.count == 3, p[1] == 0x00 { return ConnectionPriority(rawValue: p[2]).map { .connectionPriority($0) } }
            // v2 listening modes: [E7, 03|09, on 00 / off 01, room] and [E7, 04, on 00 / off 01]
            if version == .v2, p.count == 4,
               p[1] == MDRPayload.backgroundMusicType || p[1] == MDRPayload.backgroundMusicWithErrorCodeType,
               p[2] <= 0x01, let room = BGMRoomSize(rawValue: p[3]) {
                return .listeningModeSetting(type: p[1], enabled: p[2] == 0x00, room: room)
            }
            if version == .v2, p.count == 3, p[1] == MDRPayload.cinemaType, p[2] <= 0x01 {
                return .listeningModeSetting(type: p[1], enabled: p[2] == 0x00, room: nil)
            }
            return nil
        case MDRPayload.audioRetStatus, MDRPayload.audioNotifyStatus:
            // [E3, type, 00 enabled / 01 disabled, (09: error count, codes…)]
            guard version == .v2, p.count >= 3, p[2] <= 0x01,
                  [MDRPayload.backgroundMusicType, MDRPayload.cinemaType,
                   MDRPayload.backgroundMusicWithErrorCodeType].contains(p[1]) else { return nil }
            return .listeningModeAvailability(type: p[1], available: p[2] == 0x00)
        case MDRPayload.optimizerRetStatus, MDRPayload.optimizerNotifyStatus:
            // v1 [83, 01, status, phase]
            guard version == .v1, p.count == 4, p[1] == 0x01, let phase = NCOptimizerPhase(rawValue: p[3]) else { return nil }
            return .ncOptimizerPhase(phase)
        case MDRPayload.optimizerRetParam, MDRPayload.optimizerNotifyParam:
            // v1 [87, 01, personalType, personalValue, barometricType, barometricValue (atm × 10)]
            guard version == .v1, p.count == 6, p[1] == 0x01 else { return nil }
            let personal: Bool? = p[2] == 0x01 ? p[3] == 0x01 : nil
            let pressure: Double? = p[4] == 0x01 && p[5] > 0 && p[5] <= 10 ? Double(p[5]) / 10 : nil
            return .ncOptimizerResult(personalMeasured: personal, pressure: pressure)
        case MDRPayload.playRetStatus, MDRPayload.playNotifyStatus:
            // [A3, 01, status, playback] (v2 adds music/call)
            guard p.count >= 4, p[1] == MDRPayload.playbackControllerType,
                  let state = PlaybackState(rawValue: p[3]) else { return nil }
            return .playbackState(state)
        case MDRPayload.playRetParam, MDRPayload.playNotifyParam:
            // v1 [A7, 01, 20, volume]; v2 [A7, 20, volume]
            if version == .v1, p.count == 4, p[1] == MDRPayload.playbackControllerType, p[2] == MDRPayload.musicVolumeType {
                return .volume(Int(p[3]))
            }
            if version == .v2, p.count == 3, p[1] == MDRPayload.musicVolumeType { return .volume(Int(p[2])) }
            return nil
        case MDRPayload.systemReply, MDRPayload.systemNotify:
            if version == .v1, p.count == 4, p[1] == 0x05, p[2] == 0x01 { return .speakToChat(p[3] != 0) }
            if version == .v2, p.count >= 3, p[1] == 0x0C { return .speakToChat(p[2] == 0x00) }
            // Button functions: [code, 06 (v1) | 03 (v2), 02, left, right]
            if p.count == 5, p[1] == (version == .v1 ? 0x06 : 0x03), p[2] == 0x02,
               let left = EarbudButtonFunction(code: p[3]), let right = EarbudButtonFunction(code: p[4]) {
                let sides = [p[3], p[4]]
                let ambientCode: UInt8? = sides.contains(0x35) ? 0x35 : (sides.contains(0x00) ? 0x00 : nil)
                return .buttonFunctions(ButtonAssignment(left: left, right: right), ambientCode: ambientCode)
            }
            return nil
        case MDRPayload.ambientButtonReply, MDRPayload.ambientButtonNotify:
            // [code, 03, 01, 00|35, 01, 00, mode]; v1 uses these codes for something else.
            guard version == .v2, p.count == 7, p[1] == 0x03, p[2] == 0x01,
                  p[3] == 0x00 || p[3] == 0x35, p[4] == 0x01, p[5] == 0x00,
                  let cycle = AmbientButtonCycle(rawValue: p[6]) else { return nil }
            return .ambientButtonCycle(cycle, variant: p[3])
        case MDRPayload.generalSettingReply, MDRPayload.generalSettingNotify:
            guard version == .v1, p.count == 4, p[1] == 0xD2, p[2] == 0x01, p[3] <= 0x01 else { return nil }
            return .touchSensor(p[3] == 0x01)
        case MDRPayload.equalizerReply, MDRPayload.equalizerNotify:
            // [57, type, preset, count, steps…]
            guard p.count >= 3 else { return nil }
            let count = p.count >= 4 ? Int(p[3]) : 0
            if count == 0, let preset = SonyEQPreset(rawValue: p[2]) { return .equalizer(preset) }
            guard p.count >= 4 + count else { return nil }
            return .equalizerLevels(presetID: p[2], steps: Array(p[4..<4 + count]))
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
        case (.v2, 0x08): kind = .single
        case (.v1, 0x02), (.v2, 0x02), (.v2, 0x0A): kind = .chargingCase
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
        if p.count == 9, p[1] == SonyANCLayout.noiseAdaptiveSubcode {
            // [cmd, 19, valueChangeStatus, on, NC 00 / ASM 01, voice, level, autoAmbient, sensitivity]
            let mode: SoundMode = p[3] == 0x00 ? .off : (p[4] == 0x01 ? .ambientSound : .noiseCancelling)
            return .noiseAdaptiveSoundMode(mode, focusOnVoice: p[5] != 0, ambientLevel: Int(p[6]),
                                           adaptive: p[7] == 0x01,
                                           sensitivity: AdaptiveSensitivity(rawValue: p[8]) ?? .standard)
        }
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

    // MARK: Discovery and settings replies

    /// `[07, x, count, …]`: v1 lists one byte per function, v2 a
    /// (function, priority) pair per function.
    private static func decodeFunctionList(_ p: [UInt8], pairs: Bool) -> [UInt8]? {
        guard p.count >= 3 else { return nil }
        let count = Int(p[2])
        let width = pairs ? 2 : 1
        guard p.count >= 3 + count * width else { return nil }
        return (0..<count).map { p[3 + $0 * width] }
    }

    private static func prefixedString(_ p: [UInt8], at index: Int) -> (String, next: Int)? {
        guard index < p.count else { return nil }
        let length = Int(p[index])
        guard index + 1 + length <= p.count else { return nil }
        return (String(decoding: p[(index + 1)..<(index + 1 + length)], as: UTF8.self), index + 1 + length)
    }

    private static func decodeDiscovery(_ p: [UInt8], version: SonyProtocolVersion) -> SonyDeviceEvent? {
        switch p[0] {
        case 0x07:
            return decodeFunctionList(p, pairs: version == .v2).map { .supportFunctions($0, table: 1) }
        case 0x05:
            // [05, type, len, text]
            guard p.count >= 3, p[1] == 0x01 || p[1] == 0x02, let (text, _) = prefixedString(p, at: 2) else { return nil }
            return .deviceInfo(type: p[1], value: text)
        case 0x13, 0x15:
            guard version == .v2, p.count >= 3, p[1] == 0x02 else { return nil }
            return .codec(AudioCodec(rawValue: p[2]))
        case 0x19, 0x1B:
            guard version == .v1, p.count >= 3 else { return nil }
            return .codec(AudioCodec(rawValue: p[2]))
        case 0x51:
            return decodeEqualizerCapability(p, version: version)
        default:
            return nil
        }
    }

    /// v1 `[51, type, bands, steps, n, {id, name}…]`; v2 adds one byte after
    /// `steps` for type 03.
    private static func decodeEqualizerCapability(_ p: [UInt8], version: SonyProtocolVersion) -> SonyDeviceEvent? {
        guard p.count >= 5 else { return nil }
        let type = p[1], rawBands = Int(p[2]), steps = Int(p[3])
        var i = 4
        if version == .v2, type == 0x03 { i += 1 }
        guard i < p.count else { return nil }
        let count = Int(p[i])
        i += 1
        var presets: [EqualizerPresetInfo] = []
        for _ in 0..<count {
            guard i < p.count else { return nil }
            let id = p[i]
            guard let (name, next) = prefixedString(p, at: i + 1) else { return nil }
            presets.append(EqualizerPresetInfo(id: id, name: name.isEmpty ? EqualizerPresetInfo.displayName(for: id) : name))
            i = next
        }
        let hasClearBass = rawBands == 6
        let center = (version == .v2 && hasClearBass) ? 10 : max(1, (steps - 1) / 2)
        return .equalizerCapability(EqualizerCapability(inquiredType: type, presets: presets,
                                                        bandCount: hasClearBass ? 5 : rawBands,
                                                        hasClearBass: hasClearBass, stepCenter: center))
    }

    private static func decodeSettings(_ p: [UInt8], version: SonyProtocolVersion) -> SonyDeviceEvent? {
        let v1 = version == .v1
        switch p[0] {
        case MDRPayload.systemReply, MDRPayload.systemNotify:
            if v1, p.count == 4, p[1] == 0x03 { return .autoPause(p[3] == 0x01) }
            if v1, p.count == 4, p[1] == 0x04 { return .autoPowerOff(p[3]) }
            if !v1, p.count == 3, p[1] == 0x01 { return .autoPause(p[2] == 0x00) }
            return nil
        case 0xF1:
            // [F1, 04, count, ids…] (v1)
            guard v1, p.count >= 3, p[1] == 0x04, p.count >= 3 + Int(p[2]) else { return nil }
            return .autoPowerOffOptions(Array(p[3..<3 + Int(p[2])]))
        case 0x27, 0x29:
            guard !v1, p.count >= 3, p[1] == 0x04 || p[1] == 0x05 else { return nil }
            return .autoPowerOff(p[2])
        case MDRPayload.ambientButtonReply, MDRPayload.ambientButtonNotify:
            if v1, p.count == 6, p[1] == 0x05, let s = ChatSensitivity(rawValue: p[3]), let t = ChatTimeout(rawValue: p[5]) {
                return .speakToChatOptions(SpeakToChatOptions(sensitivity: s, timeout: t, voiceFocus: p[4] == 0x01))
            }
            if !v1, p.count == 4, p[1] == 0x0C, let s = ChatSensitivity(rawValue: p[2]), let t = ChatTimeout(rawValue: p[3]) {
                return .speakToChatOptions(SpeakToChatOptions(sensitivity: s, timeout: t, voiceFocus: nil))
            }
            return nil
        case 0xD1:
            if v1 {
                // [D1, slot, format, key, summary, type(01 = switch)]
                guard p.count >= 4, let (key, next) = prefixedString(p, at: 3),
                      let (_, after) = prefixedString(p, at: next), after < p.count else { return nil }
                return .generalSettingInfo(GeneralSetting(slot: p[1], key: key, isBoolean: p[after] == 0x01, value: nil))
            }
            // [D1, slot, type(00 = switch), x, key, summary]
            guard p.count >= 5, let (key, _) = prefixedString(p, at: 4) else { return nil }
            return .generalSettingInfo(GeneralSetting(slot: p[1], key: key, isBoolean: p[2] == 0x00, value: nil))
        case MDRPayload.generalSettingReply, MDRPayload.generalSettingNotify:
            // The v1 touch panel (slot D2) keeps its own event.
            guard p.count == 4, !(v1 && p[1] == 0xD2) else { return nil }
            if v1 { return p[2] == 0x01 ? .generalSettingValue(slot: p[1], value: p[3] == 0x01) : nil }
            return p[2] == 0x00 ? .generalSettingValue(slot: p[1], value: p[3] == 0x00) : nil
        default:
            return nil
        }
    }

    // MARK: Command table 2

    private static func decodeTable2(_ p: [UInt8], version: SonyProtocolVersion) -> SonyDeviceEvent? {
        guard p.count >= 2 else { return nil }
        switch p[0] {
        case 0x07:
            return decodeFunctionList(p, pairs: true).map { .supportFunctions($0, table: 2) }
        case 0x33, 0x35:
            guard p.count >= 3 else { return nil }
            return .pairingMode(p[2] == 0x01)
        case 0x47, 0x49:
            if version == .v1 {
                guard p.count == 4, p[1] == 0x01, p[2] == 0x01 else { return nil }
                return .voiceGuidance(p[3] == 0x01)
            }
            guard p.count >= 3 else { return nil }
            if p[1] == 0x20 { return .voiceGuidanceVolume(Int(Int8(bitPattern: p[2]))) }
            return p[1] <= 0x03 ? .voiceGuidance(p[2] == 0x00) : nil
        case MDRPayload.peripheralReplyParam, MDRPayload.peripheralNotifyParam:
            // On v2, inquired type 01 is the source-switch setting, not a list.
            guard let kind = PairedDeviceListKind(rawValue: p[1]),
                  (kind == .classicV1) == (version == .v1) else { return nil }
            return decodePairedDevices(p, kind: kind)
        case MDRPayload.peripheralNotifyExtendedParam:
            return decodePeripheralResult(p)
        case MDRPayload.safeListeningRetExtendedParam:
            // [5B, type, level (FF = none), errorCause]
            guard version == .v2, p.count == 4, p[1] <= 0x03 else { return nil }
            return .soundPressure(SoundPressureReading(level: p[2] == 0xFF ? nil : Int(p[2]), reasonCode: p[3]))
        case MDRPayload.systemRetStatusT2, MDRPayload.systemNotifyStatusT2:
            // [F3, 00, code]
            guard version == .v2, p.count == 3, p[1] == MDRPayload.wearingStatusType,
                  let status = WearingStatus(rawValue: p[2]) else { return nil }
            return .wearingStatus(status)
        default:
            return nil
        }
    }

    /// `[37|39, kind, count, {MAC×17, connectedStatus, [CoD×3], nameLen, name}×count, playbackDevice]`
    private static func decodePairedDevices(_ p: [UInt8], kind: PairedDeviceListKind) -> SonyDeviceEvent? {
        guard p.count >= 3 else { return nil }
        let count = Int(p[2])
        var i = 3
        var entries: [(address: String, status: UInt8, name: String)] = []
        for _ in 0..<count {
            guard i + 18 <= p.count,
                  let address = String(bytes: p[i..<i + 17], encoding: .ascii) else { return nil }
            let connected = p[i + 17]
            i += 18
            if kind == .withClassOfDevice { i += 3 }
            guard i < p.count else { return nil }
            let nameLength = Int(p[i])
            i += 1
            guard i + nameLength <= p.count else { return nil }
            let name = String(decoding: p[i..<i + nameLength], as: UTF8.self)
            i += nameLength
            entries.append((address, connected, name))
        }
        guard i < p.count else { return nil }
        let playback = p[i]
        let devices = entries.map {
            PairedDevice(address: $0.address,
                         name: $0.name.isEmpty ? $0.address : $0.name,
                         isConnected: $0.status != 0,
                         isPlaying: $0.status != 0 && $0.status == playback)
        }
        return .pairedDevices(devices, kind: kind)
    }

    private static func decodePeripheralResult(_ p: [UInt8]) -> SonyDeviceEvent? {
        if p[1] == MDRPayload.peripheralSourceSwitch {
            // [3D, 01, result, MAC×17]
            guard p.count == 20 else { return nil }
            let address = String(decoding: p[3..<20], as: UTF8.self)
            switch p[2] {
            case 0x00: return .peripheralResult(.succeeded(address: address))
            case 0x02: return .peripheralResult(.failed("Can't switch during a call."))
            case 0x03: return .peripheralResult(.failed("That device isn't playing audio over Bluetooth."))
            case 0x04: return .peripheralResult(.failed("The voice assistant is active."))
            default: return .peripheralResult(.failed("The headset couldn't switch devices."))
            }
        }
        // [3D, kind, action, result, MAC×17]; result: high nibble = action,
        // low nibble 0 success / 1 error / 2 in progress / 3 busy.
        guard let kind = PairedDeviceListKind(rawValue: p[1]), kind != .classicV1, p.count == 21 else { return nil }
        let address = String(decoding: p[4..<21], as: UTF8.self)
        switch p[3] & 0x0F {
        case 0x00: return .peripheralResult(.succeeded(address: address))
        case 0x02: return .peripheralResult(.inProgress)
        case 0x03: return .peripheralResult(.failed("The headset is busy. Try again in a moment."))
        default:
            let verb = ["disconnect", "connect", "forget"][Int(min(p[2], 2))]
            return .peripheralResult(.failed("The headset couldn't \(verb) that device."))
        }
    }
}
