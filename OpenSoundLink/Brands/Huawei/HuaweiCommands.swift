//
//  HuaweiCommands.swift
//  OpenSoundLink
//
//  Huawei / Honor command ids, the requests the driver sends and the
//  decoders for what the buds answer. Every byte here is from OpenFreebuds
//  (github.com/melianmiko/OpenFreebuds, GPL-3.0); each item names the
//  handler in openfreebuds/driver/huawei/handler/ it comes from. Tests
//  replay the device dumps from OpenFreebuds' test suite.
//
//  Foundation-only.
//

import Foundation

/// Command ids (constants/spp_commands.py and the handlers).
enum HuaweiCommands {
    static let deviceInfo = HuaweiCommand(0x01, 0x07)         // info.py
    static let battery = HuaweiCommand(0x01, 0x08)            // battery.py
    static let batteryNotify = HuaweiCommand(0x01, 0x27)
    static let doubleTapWrite = HuaweiCommand(0x01, 0x1F)     // action_dual_tap.py
    static let doubleTapRead = HuaweiCommand(0x01, 0x20)
    static let tripleTapWrite = HuaweiCommand(0x01, 0x25)     // action_triple_tap.py
    static let tripleTapRead = HuaweiCommand(0x01, 0x26)
    static let stateNotify = HuaweiCommand(0x2B, 0x03)        // state_in_ear.py, anc.py (legacy change)
    static let noiseControlWrite = HuaweiCommand(0x2B, 0x04)  // anc.py
    static let autoPauseWrite = HuaweiCommand(0x2B, 0x10)     // config_auto_pause.py
    static let autoPauseRead = HuaweiCommand(0x2B, 0x11)
    static let longTapWrite = HuaweiCommand(0x2B, 0x16)       // action_long_tap(_split).py
    static let longTapRead = HuaweiCommand(0x2B, 0x17)
    static let longTapNoiseWrite = HuaweiCommand(0x2B, 0x18)  // action_long_tap_split.py
    static let longTapNoiseRead = HuaweiCommand(0x2B, 0x19)
    static let swipeWrite = HuaweiCommand(0x2B, 0x1E)         // action_swipe_gesture.py
    static let swipeRead = HuaweiCommand(0x2B, 0x1F)
    static let wearNotify = HuaweiCommand(0x2B, 0x25)         // state_in_ear.py
    static let noiseControlRead = HuaweiCommand(0x2B, 0x2A)   // anc.py
    static let dualConnectWrite = HuaweiCommand(0x2B, 0x2E)   // dual_connect/handler.py
    static let dualConnectRead = HuaweiCommand(0x2B, 0x2F)
    static let equalizerWrite = HuaweiCommand(0x2B, 0x49)     // config_equalizer.py
    static let equalizerRead = HuaweiCommand(0x2B, 0x4A)
    static let lowLatency = HuaweiCommand(0x2B, 0x6C)         // low_latency.py (read and write)
    static let soundQualityWrite = HuaweiCommand(0x2B, 0xA2)  // sound_quality_preference.py
    static let soundQualityRead = HuaweiCommand(0x2B, 0xA3)
    /// Hardware log lines some models send on their own (logs.py drops them).
    static let logs = HuaweiCommand(0x0A, 0x0D)
}

// MARK: - Tables

/// Noise-control modes in `2B 2A` / `2B 04` (anc.py `mode_options`).
enum HuaweiNoiseMode: UInt8, Equatable {
    case off = 0            // "normal"
    case cancellation = 1
    case awareness = 2
}

/// Noise-cancelling levels (anc.py `cancel_level_options`; `dynamic` only
/// on models built with `w_cancel_dynamic`).
enum HuaweiCancelLevel: UInt8, Equatable, CaseIterable {
    case normal = 0
    case comfort = 1
    case ultra = 2
    case dynamic = 3

    var headsetLevel: HeadsetNoiseLevel {
        switch self {
        case .comfort: return .light
        case .normal: return .medium
        case .ultra: return .deep
        case .dynamic: return .automatic
        }
    }
}

/// Awareness levels on models built with `w_voice_boost`
/// (anc.py `awareness_level_options`).
enum HuaweiAwarenessLevel {
    static let voiceBoost: UInt8 = 1
    static let normal: UInt8 = 2
}

/// A gesture's action code and its title. Codes are signed bytes; -1 (FF) is off.
struct HuaweiAction: Equatable {
    var code: Int8
    var title: String

    init(_ code: Int8, _ title: String) {
        self.code = code
        self.title = title
    }
}

enum HuaweiActions {
    static let off = HuaweiAction(-1, "Off")
    static let playPause = HuaweiAction(1, "Play/Pause")
    static let next = HuaweiAction(2, "Next Track")
    static let previous = HuaweiAction(7, "Previous Track")
    static let assistant = HuaweiAction(0, "Voice Assistant")
    static let answerCall = HuaweiAction(0, "Answer Call")

    /// Double and triple tap (abstract/multi_tap.py default `_options`).
    static let tap: [HuaweiAction] = [playPause, next, previous, assistant, off]
    /// FreeBuds 3's double tap (per_model/buds_3.py `FREEBUDS_3_DOUBLE_TAP_OPTIONS`).
    static let freeBuds3DoubleTap: [HuaweiAction] = [
        HuaweiAction(0, "Voice Assistant"), HuaweiAction(1, "Play/Pause"),
        HuaweiAction(3, "Switch Noise Control"), HuaweiAction(4, "Next Track"), off
    ]
    /// During a call (multi_tap.py `_options_call`, action_long_tap_split.py `_options_lt_call`).
    static let inCall: [HuaweiAction] = [answerCall, off]
    /// Long tap, split models (action_long_tap_split.py `_options_lt`).
    static let longTap: [HuaweiAction] = [HuaweiAction(10, "Switch Noise Control"), off]
    /// Added with `w_extra_options`.
    static let longTapExtra: [HuaweiAction] = [HuaweiAction(0, "Voice Assistant"),
                                               HuaweiAction(18, "Volume Up"), HuaweiAction(19, "Volume Down")]
    /// The modes a long tap cycles through (action_long_tap_split.py `_options_anc`).
    static let longTapNoiseCycle: [HuaweiAction] = [
        HuaweiAction(1, "Off and Noise Cancelling"), HuaweiAction(2, "Off, Noise Cancelling and Awareness"),
        HuaweiAction(3, "Noise Cancelling and Awareness"), HuaweiAction(4, "Off and Awareness")
    ]
    /// FreeLace Pro's single long-tap setting (action_long_tap.py). Its code 9
    /// ("noise_control_off_an") is left out: the source's name for it is
    /// unclear, and a code it doesn't name isn't offered.
    static let legacyLongTap: [HuaweiAction] = [
        HuaweiAction(3, "Off and Noise Cancelling"), HuaweiAction(5, "Off, Noise Cancelling and Awareness"),
        HuaweiAction(6, "Noise Cancelling and Awareness"), off
    ]
    /// Swipe (action_swipe_gesture.py).
    static let swipe: [HuaweiAction] = [HuaweiAction(0, "Adjust Volume"), off]
    /// FreeLace Pro's power button (action_power_button.py).
    static let powerButton: [HuaweiAction] = [HuaweiAction(12, "Switch Device"), off]
}

/// Sound quality preference in `2B A3` / `2B A2` (sound_quality_preference.py).
enum HuaweiSoundQuality: UInt8, CaseIterable {
    case connectivity = 0
    case quality = 1

    var title: String {
        switch self {
        case .connectivity: return "Prioritise Connection"
        case .quality: return "Prioritise Sound Quality"
        }
    }
}

// MARK: - Requests

enum HuaweiRequest {
    /// A read lists the parameter types it wants, with empty values.
    static func read(_ command: HuaweiCommand, _ types: [UInt8]) -> HuaweiFrame {
        HuaweiFrame(command, types.map { HuaweiParameter($0) })
    }

    /// info.py: every type 0…31.
    static func deviceInfo() -> HuaweiFrame { read(HuaweiCommands.deviceInfo, Array(0...31)) }
    /// battery.py: `5A 00 09 00 01 08 01 00 02 00 03 00 FB B9`.
    static func battery() -> HuaweiFrame { read(HuaweiCommands.battery, [1, 2, 3]) }
    static func noiseControl() -> HuaweiFrame { read(HuaweiCommands.noiseControlRead, [1, 2]) }

    /// anc.py `set_property("mode")`: the mode, then FF. (The source means to
    /// send 00 after "off", but its check compares bytes with an int and is
    /// never true, so every mode change it has sent to real buds ends in FF.)
    static func setNoiseMode(_ mode: HuaweiNoiseMode) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.noiseControlWrite, [HuaweiParameter(1, [mode.rawValue, 0xFF])])
    }

    /// anc.py `set_property("level")`: the active mode, then the level.
    static func setNoiseLevel(mode: HuaweiNoiseMode, level: UInt8) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.noiseControlWrite, [HuaweiParameter(1, [mode.rawValue, level])])
    }

    static func equalizer() -> HuaweiFrame { read(HuaweiCommands.equalizerRead, Array(1...8)) }

    /// config_equalizer.py, a built-in preset: `2B 49 01 01 <id>`.
    static func setEqualizerPreset(_ id: UInt8) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.equalizerWrite, [HuaweiParameter(1, [id])])
    }

    static func lowLatency() -> HuaweiFrame { read(HuaweiCommands.lowLatency, [2]) }
    /// low_latency.py: `5A 00 06 00 2B 6C 01 01 01 A4 11` switches it on.
    static func setLowLatency(_ on: Bool) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.lowLatency, [HuaweiParameter(1, [on ? 1 : 0])])
    }

    static func autoPause() -> HuaweiFrame { read(HuaweiCommands.autoPauseRead, [1]) }
    /// config_auto_pause.py: `5A 00 06 00 2B 10 01 01 01 A9 56` switches it on.
    static func setAutoPause(_ on: Bool) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.autoPauseWrite, [HuaweiParameter(1, [on ? 1 : 0])])
    }

    static func soundQuality() -> HuaweiFrame { read(HuaweiCommands.soundQualityRead, [1]) }
    /// sound_quality_preference.py: `5A 00 06 00 2B A2 01 01 01 B5 EF` prefers quality.
    static func setSoundQuality(_ value: HuaweiSoundQuality) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.soundQualityWrite, [HuaweiParameter(1, [value.rawValue])])
    }

    static func dualConnect() -> HuaweiFrame { read(HuaweiCommands.dualConnectRead, [1]) }
    /// dual_connect/handler.py `_toggle_enabled`.
    static func setDualConnect(_ on: Bool) -> HuaweiFrame {
        HuaweiFrame(HuaweiCommands.dualConnectWrite, [HuaweiParameter(1, [on ? 1 : 0])])
    }

    /// Double/triple tap, swipe, long tap and the power button read types 1 and 2.
    static func gesture(_ command: HuaweiCommand) -> HuaweiFrame { read(command, [1, 2]) }

    /// A gesture write: one parameter per side (1 left, 2 right, 4 during
    /// calls), each the action code as a signed byte.
    static func setGesture(_ command: HuaweiCommand, _ values: [(type: UInt8, code: Int8)]) -> HuaweiFrame {
        HuaweiFrame(command, values.map { HuaweiParameter($0.type, [UInt8(bitPattern: $0.code)]) })
    }
}

/// Parameter types of a gesture's sides.
enum HuaweiGestureSide: UInt8 {
    case left = 1
    case right = 2
    case inCall = 4
}

// MARK: - Replies

/// Battery (battery.py): type 1 the overall level, type 2 left, right and
/// case, type 3 charging flags (OpenFreebuds reads "any flag is 01").
struct HuaweiBatteryReport: Equatable {
    var overall: Int?
    var left: Int?
    var right: Int?
    var chargingCase: Int?
    var isCharging: Bool?
}

/// Device info (info.py `descriptor`): 3 hardware, 7 software, 9 serial,
/// 10 sub-model, 15 model.
struct HuaweiDeviceInfo: Equatable {
    var hardwareVersion: String?
    var softwareVersion: String?
    var model: String?
    var subModel: String?
}

/// The noise-control reply: type 1 = [level, mode] (anc.py).
struct HuaweiNoiseReport: Equatable {
    var level: UInt8
    var mode: UInt8
}

/// The EQ reply (config_equalizer.py): type 2 the current preset (signed
/// byte), type 3 the built-in presets the buds list.
struct HuaweiEqualizerReport: Equatable {
    var current: UInt8?
    var available: [UInt8]
}

/// A gesture reply: types 1 and 2 the sides, 3 the codes the buds offer,
/// 4 the in-call action (abstract/multi_tap.py).
struct HuaweiGestureReport: Equatable {
    var left: Int8?
    var right: Int8?
    var inCall: Int8?
    var available: [Int8]?
}

enum HuaweiReply {

    private static func byte(_ value: [UInt8]?) -> UInt8? {
        guard let value = value, value.count == 1 else { return nil }
        return value[0]
    }

    static func battery(_ frame: HuaweiFrame) -> HuaweiBatteryReport? {
        var report = HuaweiBatteryReport()
        report.overall = byte(frame.value(1)).map(Int.init)
        if let parts = frame.value(2), parts.count == 3 {
            report.left = Int(parts[0])
            report.right = Int(parts[1])
            report.chargingCase = Int(parts[2])
        }
        if let flags = frame.value(3), !flags.isEmpty { report.isCharging = flags.contains(1) }
        guard report.overall != nil || report.left != nil else { return nil }
        return report
    }

    static func deviceInfo(_ frame: HuaweiFrame) -> HuaweiDeviceInfo {
        func text(_ type: UInt8) -> String? {
            guard let value = frame.value(type), !value.isEmpty,
                  let string = String(bytes: value, encoding: .utf8) else { return nil }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return trimmed.isEmpty ? nil : trimmed
        }
        return HuaweiDeviceInfo(hardwareVersion: text(3), softwareVersion: text(7), model: text(15), subModel: text(10))
    }

    static func noiseControl(_ frame: HuaweiFrame) -> HuaweiNoiseReport? {
        guard let value = frame.value(1), value.count == 2 else { return nil }
        return HuaweiNoiseReport(level: value[0], mode: value[1])
    }

    static func equalizer(_ frame: HuaweiFrame) -> HuaweiEqualizerReport {
        HuaweiEqualizerReport(current: byte(frame.value(2)), available: frame.value(3) ?? [])
    }

    /// Low latency: type 2, 1 = on (low_latency.py).
    static func lowLatency(_ frame: HuaweiFrame) -> Bool? { byte(frame.value(2)).map { $0 == 1 } }

    /// Auto-pause: type 1, 1 = on (config_auto_pause.py).
    static func autoPause(_ frame: HuaweiFrame) -> Bool? { byte(frame.value(1)).map { $0 == 1 } }

    /// Sound quality: type 2 (sound_quality_preference.py).
    static func soundQuality(_ frame: HuaweiFrame) -> HuaweiSoundQuality? {
        byte(frame.value(2)).flatMap(HuaweiSoundQuality.init(rawValue:))
    }

    /// Dual connect: type 1, 1 = on (dual_connect/handler.py).
    static func dualConnect(_ frame: HuaweiFrame) -> Bool? { byte(frame.value(1)).map { $0 == 1 } }

    static func gesture(_ frame: HuaweiFrame) -> HuaweiGestureReport {
        func signed(_ type: UInt8) -> Int8? { byte(frame.value(type)).map { Int8(bitPattern: $0) } }
        return HuaweiGestureReport(left: signed(1), right: signed(2), inCall: signed(4),
                                   available: frame.value(3).map { $0.map { Int8(bitPattern: $0) } })
    }

    /// Wearing (state_in_ear.py). `2B 25`: types 1 and 2, one per earbud
    /// (OpenFreebuds reads "both are 1" as in ear; which is left is not
    /// named). `2B 03`: type 8 or 9, 1 = in ear.
    static func wear(_ frame: HuaweiFrame) -> (first: Bool, second: Bool)? {
        guard frame.command == HuaweiCommands.wearNotify,
              let first = byte(frame.value(1)), let second = byte(frame.value(2)) else { return nil }
        return (first == 1, second == 1)
    }

    static func legacyInEar(_ frame: HuaweiFrame) -> Bool? {
        guard frame.command == HuaweiCommands.stateNotify else { return nil }
        let value = frame.value(8) ?? frame.value(9)
        return byte(value).map { $0 == 1 }
    }

    /// anc.py `OfbHuaweiAncLegacyChangeHandler`: a `2B 03` whose type 1 is
    /// 0…2 means the mode changed on the buds; read it again.
    static func legacyNoiseChange(_ frame: HuaweiFrame) -> Bool {
        guard frame.command == HuaweiCommands.stateNotify, let value = byte(frame.value(1)) else { return false }
        return value <= 2
    }
}
